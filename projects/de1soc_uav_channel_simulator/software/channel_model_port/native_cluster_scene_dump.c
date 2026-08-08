#include <stdint.h>
#include <stdio.h>

#include "channel_model_port.h"
#include "random_streams_generated.h"

int main(int argc, char **argv)
{
    static const struct channel_model_config config = {
        3, 20, 2, 1, 5, 4, 80, 20, 250000000
    };
    const char *path = argc > 1 ? argv[1] : "native_cluster_scene.bin";
    struct channel_model_output output;
    FILE *file;
    int status;

    channel_random_streams_init();
    status = channel_model_generate_vitis(&config, &output);
    if (status != 0 || output.cluster_scene == NULL ||
        output.cluster_scene_bytes == 0u) {
        fprintf(stderr, "model/scene failure status=%d bytes=%u\n",
                status, output.cluster_scene_bytes);
        return 1;
    }
    file = fopen(path, "wb");
    if (file == NULL)
        return 2;
    if (fwrite(output.cluster_scene, 1u, output.cluster_scene_bytes, file) !=
        output.cluster_scene_bytes) {
        fclose(file);
        return 3;
    }
    fclose(file);
    printf("NATIVE_CLUSTER_SCENE_PASS bytes=%u snapshots=%u records=%u\n",
           output.cluster_scene_bytes, output.cluster_scene_snapshots,
           output.cluster_scene_records);
    return 0;
}
