#ifndef DE1SOC_USB_HID_H
#define DE1SOC_USB_HID_H

#include <stdint.h>

/* Stable, polling input ABI shared by every bare-metal game. */
enum {
    USB_KEY_UP       = 1u << 0,
    USB_KEY_DOWN     = 1u << 1,
    USB_KEY_LEFT     = 1u << 2,
    USB_KEY_RIGHT    = 1u << 3,
    USB_KEY_FIRE     = 1u << 4,
    USB_KEY_USE      = 1u << 5,
    USB_KEY_ESCAPE   = 1u << 6,
    USB_KEY_ENTER    = 1u << 7,
    USB_KEY_JUMP     = 1u << 8,
    USB_KEY_SPRINT   = 1u << 9,
    USB_KEY_STRAFE_L = 1u << 10,
    USB_KEY_STRAFE_R = 1u << 11,
    USB_KEY_TAB      = 1u << 12,
    USB_KEY_CROUCH   = 1u << 13,
    USB_KEY_INVENTORY = 1u << 14,
    USB_KEY_SLOT1    = 1u << 15,
    USB_KEY_SLOT2    = 1u << 16,
    USB_KEY_SLOT3    = 1u << 17,
    USB_KEY_SLOT4    = 1u << 18,
    USB_KEY_SLOT5    = 1u << 19,
    USB_KEY_SLOT6    = 1u << 20,
    USB_KEY_SLOT7    = 1u << 21,
    USB_KEY_SLOT8    = 1u << 22,
    USB_KEY_SLOT9    = 1u << 23,
    USB_KEY_PAUSE    = 1u << 24
};

enum {
    USB_HID_OFF = 0,
    USB_HID_CORE_READY,
    USB_HID_ROOT_HUB,
    USB_HID_ENUMERATING,
    USB_HID_READY,
    USB_HID_NO_DEVICE,
    USB_HID_ERROR
};

typedef struct {
    uint32_t magic;          /* "UHID" */
    uint32_t status;
    uint32_t error;
    uint32_t frame;
    uint32_t key_mask;
    int32_t mouse_dx;
    int32_t mouse_dy;
    int32_t mouse_wheel;
    uint32_t mouse_buttons;
    uint32_t keyboard_count;
    uint32_t mouse_count;
    uint32_t hub_vid_pid;
    uint32_t device_vid_pid[2];
    uint32_t transfer_errors;
    uint32_t report_count;
} usb_hid_state_t;

int usb_hid_init(void);
void usb_hid_poll(void);
const volatile usb_hid_state_t *usb_hid_state(void);
uint32_t usb_hid_key_mask(void);
int usb_hid_key_down(uint8_t usage);
uint8_t usb_hid_modifiers(void);
void usb_hid_take_mouse(int *dx, int *dy, int *wheel, uint32_t *buttons);

#endif
