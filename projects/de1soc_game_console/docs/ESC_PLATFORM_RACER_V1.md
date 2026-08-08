# ESC / Platform / Racer V1

## Exit bug

The shared input layer correctly detected USB HID Escape, but passed it into
the same 72-frame hold filter used for the four-button board chord. A normal
Escape tap therefore ended before the hold counter reached its threshold.

The fixed contract is:

- USB keyboard Escape: immediate return to the console menu;
- all-four-board-button chord: retain the 72-frame anti-accidental hold;
- JTAG diagnostic `ESC1`: exercise the same immediate-return branch;
- every resident game calls the same common exit function.

## Mushroom Quest

An original 640x480 side-scrolling platform game has been added as slot 8.
It includes:

- scrolling world and parallax background;
- running, facing, jumping, gravity, platforms, and landing collision;
- break-block style elevated routes and pipes;
- collectible coins;
- patrol enemies, stomp attacks, damage flash, and three lives;
- persistent best coin score;
- immediate Escape return to menu.

Controls: left/right move, A/Enter/jump input jumps, Escape exits.

## Nova Grand Prix

A new Grand Prix configuration has been added as slot 9. It includes:

- 640x480 pseudo-3D road projection;
- track curvature and roadside depth cues;
- eight rivals, collision and lives;
- acceleration, lane steering, nitro/drift charging;
- lap, time, position, speed, and nitro HUD;
- a higher 16-step maximum speed than the existing Turbo Kart mode;
- immediate Escape return to menu.

Controls: left/right steer, A accelerates, B plus steering charges/releases
nitro, Escape exits.

## Verification

Host build:

- Arm GNU bare-metal build passed;
- host build passed `-Wall -Wextra -Werror`;
- complete built-in self-test passed;
- `esc_immediate=pass`;
- platform and Grand Prix each ran 48 deterministic test frames.

Real-board JTAG:

- Ultra Escape: entered `0x554c5432`, returned to menu `0x47435331`;
- platform: entered `0x504c5431`, frames 503 -> 530, GPU fault 0;
- Grand Prix: entered `0x47505231`, frames 595 -> 647, GPU fault 0;
- both new games returned to menu;
- final marker: `ESC_PLATFORM_RACER_HARDWARE_PASS`.

Program artifact:

- `software/game_console/build/game_console.bin`
- size: 5,269,992 bytes
- SHA-256:
  `268e010c576b82a8af49a37b57abe536acb7c352e239a731120113b6ad3499fc`

