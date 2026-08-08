#include <stdint.h>
#include "model_generated.h"

#define GPU_BASE 0xff200000u
#define NPU_BASE 0xff240000u
#define FB_BASE 0x20000000u
#define FB_WIDTH 640
#define FB_HEIGHT 480
#define IM2COL_BASE 0x0a000000u
#define NPU_OUTPUT_BASE 0x0e000000u
#define DIAG_BASE 0x03feb000u

#define GPU_REG_CONTROL 4u
#define GPU_REG_FRONT_BUFFER 16u

#define NPU_REG_ID 0x0000u
#define NPU_REG_CAPS 0x0001u
#define NPU_REG_CONTROL 0x0004u
#define NPU_REG_STATUS 0x0005u
#define NPU_REG_K_GROUPS 0x0006u
#define NPU_REG_PIXELS 0x0007u
#define NPU_REG_INPUT_BASE 0x0008u
#define NPU_REG_INPUT_STRIDE 0x0009u
#define NPU_REG_OUTPUT_BASE 0x000au
#define NPU_REG_ACTIVE_CHANNELS 0x000bu
#define NPU_REG_CYCLES 0x000cu
#define NPU_BIAS_BASE 0x0100u
#define NPU_MULT_BASE 0x0140u
#define NPU_SHIFT_ZERO_BASE 0x0180u
#define NPU_LUT_BASE 0x0200u
#define NPU_WEIGHT_BASE 0x1000u
#define NPU_WEIGHT_STRIDE 0x0400u

#define OP_CONV 1u
#define OP_ADD 2u
#define OP_CONCAT 3u
#define OP_RESIZE 4u
#define OP_MAXPOOL 5u
#define FLAG_SILU 1u

#define RGB565(r,g,b) \
    (uint16_t)((((uint16_t)(r) & 0xf8u) << 8) | \
               (((uint16_t)(g) & 0xfcu) << 3) | ((uint16_t)(b) >> 3))

typedef struct {
    uint32_t magic;
    uint32_t stage;
    uint32_t layer;
    uint32_t npu_id;
    uint32_t npu_caps;
    uint32_t detections;
    uint32_t total_npu_cycles;
    uint32_t error;
} diagnostics_t;

typedef struct {
    float x0, y0, x1, y1, confidence;
    uint32_t class_id;
} detection_t;

static volatile uint32_t * const gpu = (volatile uint32_t *)GPU_BASE;
static volatile uint32_t * const npu = (volatile uint32_t *)NPU_BASE;
static volatile diagnostics_t * const diag = (volatile diagnostics_t *)DIAG_BASE;

static void dsb(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

static void copy_bytes(void *destination, const void *source, uint32_t count)
{
    uint8_t *dst = (uint8_t *)destination;
    const uint8_t *src = (const uint8_t *)source;
    while (count--)
        *dst++ = *src++;
}

static void fill_bytes(void *destination, uint8_t value, uint32_t count)
{
    uint8_t *dst = (uint8_t *)destination;
    while (count--)
        *dst++ = value;
}

static int32_t round_float(float value)
{
    return value >= 0.0f ? (int32_t)(value + 0.5f) :
                           (int32_t)(value - 0.5f);
}

static int8_t saturate_int8(int32_t value)
{
    if (value > 127)
        return 127;
    if (value < -128)
        return -128;
    return (int8_t)value;
}

static uint32_t align16(uint32_t value)
{
    return (value + 15u) & ~15u;
}

static void build_im2col(const model_tensor_t *input,
                         const model_tensor_t *output,
                         uint32_t kernel, uint32_t stride, uint32_t pad,
                         uint32_t *row_stride_out, uint32_t *groups_out)
{
    const int8_t *src = (const int8_t *)(uintptr_t)input->address;
    uint8_t *workspace = (uint8_t *)(uintptr_t)IM2COL_BASE;
    uint32_t k_scalars = input->c * kernel * kernel;
    uint32_t groups = (k_scalars + 2u) / 3u;
    uint32_t row_stride = align16(((groups + 3u) / 4u) * 16u);
    uint32_t oy, ox, channel, ky, kx;

    for (oy = 0; oy < output->h; ++oy) {
        for (ox = 0; ox < output->w; ++ox) {
            uint32_t pixel = oy * output->w + ox;
            uint8_t *row = workspace + pixel * row_stride;
            uint32_t scalar = 0;
            fill_bytes(row, 0, row_stride);
            for (channel = 0; channel < input->c; ++channel) {
                for (ky = 0; ky < kernel; ++ky) {
                    int32_t iy = (int32_t)(oy * stride + ky) - (int32_t)pad;
                    for (kx = 0; kx < kernel; ++kx, ++scalar) {
                        int32_t ix = (int32_t)(ox * stride + kx) - (int32_t)pad;
                        uint8_t value = 0;
                        uint32_t group = scalar / 3u;
                        uint32_t lane = scalar % 3u;
                        if (iy >= 0 && iy < input->h && ix >= 0 && ix < input->w)
                            value = (uint8_t)src[
                                channel * input->h * input->w +
                                (uint32_t)iy * input->w + (uint32_t)ix];
                        row[(group / 4u) * 16u + (group % 4u) * 4u + lane] = value;
                    }
                }
            }
        }
    }
    *row_stride_out = row_stride;
    *groups_out = groups;
}

static int run_conv(const model_layer_t *layer)
{
    const model_tensor_t *input = &model_tensors[layer->input[0]];
    const model_tensor_t *output = &model_tensors[layer->output];
    const int8_t *weights = (const int8_t *)(uintptr_t)
        (MODEL_PACKAGE_BASE + layer->weight_offset);
    const int32_t *bias = (const int32_t *)(uintptr_t)
        (MODEL_PACKAGE_BASE + layer->bias_offset);
    const int16_t *multiplier = (const int16_t *)(uintptr_t)
        (MODEL_PACKAGE_BASE + layer->mult_offset);
    const uint8_t *shift = (const uint8_t *)(uintptr_t)
        (MODEL_PACKAGE_BASE + layer->shift_offset);
    int8_t *destination = (int8_t *)(uintptr_t)output->address;
    uint32_t row_stride, groups;
    uint32_t pixels = output->h * output->w;
    uint32_t k_scalars = input->c * layer->kernel * layer->kernel;
    uint32_t oc_base, bank, group, lane, pixel;

    build_im2col(input, output, layer->kernel, layer->stride, layer->pad,
                 &row_stride, &groups);
    dsb();

    if (layer->flags & FLAG_SILU) {
        const uint8_t *lut = (const uint8_t *)(uintptr_t)
            (MODEL_PACKAGE_BASE + layer->lut_offset);
        for (group = 0; group < 256u; ++group)
            npu[NPU_LUT_BASE + group] = lut[group];
    }

    for (oc_base = 0; oc_base < output->c; oc_base += 10u) {
        uint32_t active = output->c - oc_base;
        if (active > 10u)
            active = 10u;
        for (bank = 0; bank < active; ++bank) {
            uint32_t global_oc = oc_base + bank;
            const int8_t *channel_weights =
                weights + global_oc * k_scalars;
            npu[NPU_BIAS_BASE + bank] = (uint32_t)bias[global_oc];
            npu[NPU_MULT_BASE + bank] = (uint16_t)multiplier[global_oc];
            npu[NPU_SHIFT_ZERO_BASE + bank] =
                ((uint32_t)shift[global_oc] << 8);
            for (group = 0; group < groups; ++group) {
                uint32_t packed = 0;
                for (lane = 0; lane < 3u; ++lane) {
                    uint32_t index = group * 3u + lane;
                    uint8_t value = index < k_scalars ?
                        (uint8_t)channel_weights[index] : 0u;
                    packed |= (uint32_t)value << (lane * 8u);
                }
                npu[NPU_WEIGHT_BASE + bank * NPU_WEIGHT_STRIDE + group] =
                    packed;
            }
        }
        npu[NPU_REG_CONTROL] = 2u;
        npu[NPU_REG_K_GROUPS] = groups;
        npu[NPU_REG_PIXELS] = pixels;
        npu[NPU_REG_INPUT_BASE] = IM2COL_BASE;
        npu[NPU_REG_INPUT_STRIDE] = row_stride;
        npu[NPU_REG_OUTPUT_BASE] = NPU_OUTPUT_BASE;
        npu[NPU_REG_ACTIVE_CHANNELS] = active;
        dsb();
        npu[NPU_REG_CONTROL] =
            1u | ((layer->flags & FLAG_SILU) ? (3u << 8) : (1u << 8));
        dsb();
        {
            uint32_t timeout = 0x40000000u;
            while ((npu[NPU_REG_STATUS] & 2u) == 0u && --timeout)
                ;
            if (!timeout || (npu[NPU_REG_STATUS] & 4u))
                return 0;
        }
        diag->total_npu_cycles += npu[NPU_REG_CYCLES];
        {
            const int8_t *blocked = (const int8_t *)(uintptr_t)NPU_OUTPUT_BASE;
            for (pixel = 0; pixel < pixels; ++pixel)
                for (bank = 0; bank < active; ++bank)
                    destination[(oc_base + bank) * pixels + pixel] =
                        blocked[pixel * 16u + bank];
        }
    }
    return 1;
}

static void run_add(const model_layer_t *layer)
{
    const model_tensor_t *output = &model_tensors[layer->output];
    int8_t *dst = (int8_t *)(uintptr_t)output->address;
    uint32_t index, input_index;
    for (index = 0; index < output->bytes; ++index) {
        float value = 0.0f;
        for (input_index = 0; input_index < layer->input_count; ++input_index) {
            const model_tensor_t *input =
                &model_tensors[layer->input[input_index]];
            const int8_t *src = (const int8_t *)(uintptr_t)input->address;
            value += src[index] * input->scale;
        }
        dst[index] = saturate_int8(round_float(value / output->scale));
    }
}

static void run_concat(const model_layer_t *layer)
{
    const model_tensor_t *output = &model_tensors[layer->output];
    int8_t *dst = (int8_t *)(uintptr_t)output->address;
    uint32_t cursor = 0, input_index, index;
    for (input_index = 0; input_index < layer->input_count; ++input_index) {
        const model_tensor_t *input =
            &model_tensors[layer->input[input_index]];
        const int8_t *src = (const int8_t *)(uintptr_t)input->address;
        float ratio = input->scale / output->scale;
        for (index = 0; index < input->bytes; ++index)
            dst[cursor++] = saturate_int8(round_float(src[index] * ratio));
    }
}

static void run_resize(const model_layer_t *layer)
{
    const model_tensor_t *input = &model_tensors[layer->input[0]];
    const model_tensor_t *output = &model_tensors[layer->output];
    const int8_t *src = (const int8_t *)(uintptr_t)input->address;
    int8_t *dst = (int8_t *)(uintptr_t)output->address;
    uint32_t c, y, x;
    float ratio = input->scale / output->scale;
    for (c = 0; c < output->c; ++c)
        for (y = 0; y < output->h; ++y)
            for (x = 0; x < output->w; ++x) {
                uint32_t iy = y * input->h / output->h;
                uint32_t ix = x * input->w / output->w;
                int8_t value = src[c * input->h * input->w +
                                   iy * input->w + ix];
                dst[c * output->h * output->w + y * output->w + x] =
                    saturate_int8(round_float(value * ratio));
            }
}

static void run_maxpool(const model_layer_t *layer)
{
    const model_tensor_t *input = &model_tensors[layer->input[0]];
    const model_tensor_t *output = &model_tensors[layer->output];
    const int8_t *src = (const int8_t *)(uintptr_t)input->address;
    int8_t *dst = (int8_t *)(uintptr_t)output->address;
    uint32_t c, y, x, ky, kx;
    for (c = 0; c < output->c; ++c)
        for (y = 0; y < output->h; ++y)
            for (x = 0; x < output->w; ++x) {
                int32_t maximum = -128;
                for (ky = 0; ky < layer->kernel; ++ky) {
                    int32_t iy = (int32_t)(y * layer->stride + ky) -
                                 (int32_t)layer->pad;
                    for (kx = 0; kx < layer->kernel; ++kx) {
                        int32_t ix = (int32_t)(x * layer->stride + kx) -
                                     (int32_t)layer->pad;
                        if (iy >= 0 && iy < input->h &&
                            ix >= 0 && ix < input->w) {
                            int32_t value = src[c * input->h * input->w +
                                (uint32_t)iy * input->w + (uint32_t)ix];
                            if (value > maximum)
                                maximum = value;
                        }
                    }
                }
                dst[c * output->h * output->w + y * output->w + x] =
                    (int8_t)maximum;
            }
}

static float fast_sigmoid(float value)
{
    float base;
    uint32_t i;
    if (value > 12.0f)
        return 0.999994f;
    if (value < -12.0f)
        return 0.000006f;
    base = 1.0f - value / 256.0f;
    for (i = 0; i < 8u; ++i)
        base *= base;
    return 1.0f / (1.0f + base);
}

static float overlap_iou(const detection_t *a, const detection_t *b)
{
    float left = a->x0 > b->x0 ? a->x0 : b->x0;
    float top = a->y0 > b->y0 ? a->y0 : b->y0;
    float right = a->x1 < b->x1 ? a->x1 : b->x1;
    float bottom = a->y1 < b->y1 ? a->y1 : b->y1;
    float iw = right > left ? right - left : 0.0f;
    float ih = bottom > top ? bottom - top : 0.0f;
    float area_a = (a->x1 - a->x0) * (a->y1 - a->y0);
    float area_b = (b->x1 - b->x0) * (b->y1 - b->y0);
    return (iw * ih) / (area_a + area_b - iw * ih + 0.000001f);
}

static uint32_t decode_detections(detection_t *kept, uint32_t kept_limit)
{
    static const float anchors[3][3][2] = {
        {{10,13},{16,30},{33,23}},
        {{30,61},{62,45},{59,119}},
        {{116,90},{156,198},{373,326}}
    };
    static const float strides[3] = {8,16,32};
    detection_t candidates[64];
    uint32_t candidate_count = 0, level, anchor, y, x, class_id;
    uint32_t i, j, best;

    for (level = 0; level < 3u; ++level) {
        const model_tensor_t *tensor =
            &model_tensors[model_detect_tensors[level]];
        const int8_t *raw = (const int8_t *)(uintptr_t)tensor->address;
        uint32_t plane = tensor->h * tensor->w;
        for (anchor = 0; anchor < 3u; ++anchor)
            for (y = 0; y < tensor->h; ++y)
                for (x = 0; x < tensor->w; ++x) {
                    uint32_t pixel = y * tensor->w + x;
                    uint32_t base_channel = anchor * 85u;
                    float objectness = fast_sigmoid(
                        raw[(base_channel + 4u) * plane + pixel] * tensor->scale);
                    float best_class = 0.0f;
                    uint32_t best_class_id = 0;
                    if (objectness < 0.20f)
                        continue;
                    for (class_id = 0; class_id < 80u; ++class_id) {
                        float score = fast_sigmoid(
                            raw[(base_channel + 5u + class_id) * plane + pixel] *
                            tensor->scale);
                        if (score > best_class) {
                            best_class = score;
                            best_class_id = class_id;
                        }
                    }
                    if (objectness * best_class >= 0.25f &&
                        candidate_count < 64u) {
                        float sx = fast_sigmoid(
                            raw[(base_channel + 0u) * plane + pixel] * tensor->scale);
                        float sy = fast_sigmoid(
                            raw[(base_channel + 1u) * plane + pixel] * tensor->scale);
                        float sw = fast_sigmoid(
                            raw[(base_channel + 2u) * plane + pixel] * tensor->scale);
                        float sh = fast_sigmoid(
                            raw[(base_channel + 3u) * plane + pixel] * tensor->scale);
                        float cx = (sx * 2.0f - 0.5f + x) * strides[level];
                        float cy = (sy * 2.0f - 0.5f + y) * strides[level];
                        float bw = sw * sw * 4.0f * anchors[level][anchor][0];
                        float bh = sh * sh * 4.0f * anchors[level][anchor][1];
                        detection_t *item = &candidates[candidate_count++];
                        item->x0 = cx - bw * 0.5f;
                        item->y0 = cy - bh * 0.5f;
                        item->x1 = cx + bw * 0.5f;
                        item->y1 = cy + bh * 0.5f;
                        item->confidence = objectness * best_class;
                        item->class_id = best_class_id;
                    }
                }
    }

    for (i = 0; i < candidate_count; ++i) {
        best = i;
        for (j = i + 1; j < candidate_count; ++j)
            if (candidates[j].confidence > candidates[best].confidence)
                best = j;
        if (best != i) {
            detection_t temp = candidates[i];
            candidates[i] = candidates[best];
            candidates[best] = temp;
        }
    }
    {
        uint32_t count = 0;
        for (i = 0; i < candidate_count && count < kept_limit; ++i) {
            int suppress = 0;
            for (j = 0; j < count; ++j)
                if (candidates[i].class_id == kept[j].class_id &&
                    overlap_iou(&candidates[i], &kept[j]) > 0.45f)
                    suppress = 1;
            if (!suppress)
                kept[count++] = candidates[i];
        }
        return count;
    }
}

static void pixel(int32_t x, int32_t y, uint16_t color)
{
    volatile uint16_t *fb = (volatile uint16_t *)(uintptr_t)FB_BASE;
    if (x >= 0 && x < FB_WIDTH && y >= 0 && y < FB_HEIGHT)
        fb[y * FB_WIDTH + x] = color;
}

static void fill_rect(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                      uint16_t color)
{
    int32_t x, y;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 >= FB_WIDTH) x1 = FB_WIDTH - 1;
    if (y1 >= FB_HEIGHT) y1 = FB_HEIGHT - 1;
    for (y = y0; y <= y1; ++y)
        for (x = x0; x <= x1; ++x)
            pixel(x, y, color);
}

static void box(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                uint16_t color)
{
    int32_t thickness;
    for (thickness = 0; thickness < 3; ++thickness) {
        fill_rect(x0 + thickness, y0 + thickness,
                  x1 - thickness, y0 + thickness, color);
        fill_rect(x0 + thickness, y1 - thickness,
                  x1 - thickness, y1 - thickness, color);
        fill_rect(x0 + thickness, y0 + thickness,
                  x0 + thickness, y1 - thickness, color);
        fill_rect(x1 - thickness, y0 + thickness,
                  x1 - thickness, y1 - thickness, color);
    }
}

static const uint8_t *glyph(char c)
{
    static const uint8_t blank[5]={0,0,0,0,0};
    static const uint8_t digits[10][5]={
        {62,81,73,69,62},{0,66,127,64,0},{66,97,81,73,70},
        {33,65,69,75,49},{24,20,18,127,16},{39,69,69,69,57},
        {60,74,73,73,48},{1,113,9,5,3},{54,73,73,73,54},
        {6,73,73,41,30}};
    static const uint8_t letters[26][5]={
        {126,17,17,17,126},{127,73,73,73,54},{62,65,65,65,34},
        {127,65,65,34,28},{127,73,73,73,65},{127,9,9,9,1},
        {62,65,73,73,122},{127,8,8,8,127},{0,65,127,65,0},
        {32,64,65,63,1},{127,8,20,34,65},{127,64,64,64,64},
        {127,2,12,2,127},{127,4,8,16,127},{62,65,65,65,62},
        {127,9,9,9,6},{62,65,81,33,94},{127,9,25,41,70},
        {38,73,73,73,50},{1,1,127,1,1},{63,64,64,64,63},
        {31,32,64,32,31},{63,64,56,64,63},{99,20,8,20,99},
        {3,4,120,4,3},{97,81,73,69,67}};
    if (c >= '0' && c <= '9') return digits[(uint32_t)(c-'0')];
    if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
    if (c >= 'A' && c <= 'Z') return letters[(uint32_t)(c-'A')];
    return blank;
}

static void text(int32_t x, int32_t y, const char *message,
                 uint16_t color, int32_t scale)
{
    while (*message) {
        const uint8_t *columns = glyph(*message++);
        int32_t cx, cy, sx, sy;
        for (cx = 0; cx < 5; ++cx)
            for (cy = 0; cy < 7; ++cy)
                if (columns[cx] & (1u << cy))
                    for (sy = 0; sy < scale; ++sy)
                        for (sx = 0; sx < scale; ++sx)
                            pixel(x + cx * scale + sx,
                                  y + cy * scale + sy, color);
        x += 6 * scale;
    }
}

static void draw_results(const detection_t *detections, uint32_t count)
{
    uint32_t i;
    uint16_t green = RGB565(39, 232, 171);
    uint16_t cyan = RGB565(36, 190, 255);
    uint16_t dark = RGB565(7, 17, 31);
    uint16_t white = RGB565(235, 245, 255);
    fill_rect(0, 0, 639, 31, dark);
    text(12, 8, "FPGA NPU YOLOV5N INT8", white, 2);
    for (i = 0; i < count; ++i) {
        int32_t x0 = round_float(detections[i].x0 * 4.0f);
        int32_t y0 = round_float(detections[i].y0 * 3.0f);
        int32_t x1 = round_float(detections[i].x1 * 4.0f);
        int32_t y1 = round_float(detections[i].y1 * 3.0f);
        uint16_t color = detections[i].class_id == 5u ? cyan : green;
        const char *name = detections[i].class_id == 0u ? "PERSON" :
                           detections[i].class_id == 5u ? "BUS" : "OBJECT";
        int32_t width = 12 + 12 * 6 * (detections[i].class_id == 0u ? 6 : 3);
        if (y0 < 48) y0 = 48;
        box(x0, y0, x1, y1, color);
        fill_rect(x0, y0 - 22, x0 + width, y0 - 1, color);
        text(x0 + 5, y0 - 18, name, dark, 2);
    }
}

void runtime_main(void)
{
    uint32_t layer_index;
    detection_t detections[20];
    uint32_t detection_count;

    diag->magic = 0x594f4c4fu; /* YOLO */
    diag->stage = 1;
    diag->layer = 0;
    diag->detections = 0;
    diag->total_npu_cycles = 0;
    diag->error = 0;
    diag->npu_id = npu[NPU_REG_ID];
    diag->npu_caps = npu[NPU_REG_CAPS];
    if (diag->npu_id != 0x4e504431u) {
        diag->error = 1;
        for (;;) ;
    }

    copy_bytes((void *)(uintptr_t)model_tensors[0].address,
               (const void *)(uintptr_t)(MODEL_PACKAGE_BASE + MODEL_INPUT_OFFSET),
               model_tensors[0].bytes);
    copy_bytes((void *)(uintptr_t)FB_BASE,
               (const void *)(uintptr_t)(MODEL_PACKAGE_BASE + MODEL_DISPLAY_OFFSET),
               FB_WIDTH * FB_HEIGHT * 2u);
    dsb();
    gpu[GPU_REG_FRONT_BUFFER] = FB_BASE;
    gpu[GPU_REG_CONTROL] = 2u;
    diag->stage = 2;

    for (layer_index = 0; layer_index < MODEL_LAYER_COUNT; ++layer_index) {
        const model_layer_t *layer = &model_layers[layer_index];
        diag->layer = layer_index;
        if (layer->op == OP_CONV) {
            if (!run_conv(layer)) {
                diag->error = 0x10000u | layer_index;
                for (;;) ;
            }
        } else if (layer->op == OP_ADD) {
            run_add(layer);
        } else if (layer->op == OP_CONCAT) {
            run_concat(layer);
        } else if (layer->op == OP_RESIZE) {
            run_resize(layer);
        } else if (layer->op == OP_MAXPOOL) {
            run_maxpool(layer);
        } else {
            diag->error = 0x20000u | layer_index;
            for (;;) ;
        }
    }
    diag->stage = 3;
    detection_count = decode_detections(detections, 20u);
    diag->detections = detection_count;
    draw_results(detections, detection_count);
    dsb();
    gpu[GPU_REG_FRONT_BUFFER] = FB_BASE;
    gpu[GPU_REG_CONTROL] = 2u;
    diag->stage = 4;
    for (;;)
        __asm__ volatile("wfi");
}
