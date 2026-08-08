# Fighter / Ultra V3

## Scope

This release fixes the fighter sprite ghost-body defect, replaces the
two-frame-looking motion with 16-frame state-driven animation, and adds a
complete giant-hero versus kaiju fighting game to the bare-metal console.
No Linux, TF-card boot chain, or new FPGA bitstream is required.

## Root cause and fix

The previous sprite builder extracted each pose with a fixed rectangular
crop. Several source cells contained pixels from a neighbouring pose. Those
pixels were encoded as valid alpha and therefore appeared as half of another
body beside the moving fighter.

`tools/build_fighter97_assets.py` now:

1. labels all alpha connected components in every source cell;
2. retains only the largest connected subject;
3. crops that isolated subject to its actual bounds;
4. scales the subject and repeats the connected-component gate to remove
   one-pixel resize islands;
5. writes a 16-frame FSPR v1 resource with per-frame bounds and anchors.

`tools/validate_fspr.py` rejects an asset unless every frame has exactly one
alpha-connected subject and valid dimensions, bounds, and anchors.

## Animation map

Both normal fighters and giant fighters use the same state table:

| Frame | Purpose |
| ---: | --- |
| 0-1 | idle breathing |
| 2-3 | walk cycle |
| 4 | crouch |
| 5-7 | jump rise, apex, fall |
| 8-10 | punch anticipation, contact, recovery |
| 11-13 | kick anticipation, contact, recovery |
| 14 | hit reaction |
| 15 | knockdown |

Frame selection is driven by gameplay state, action timer, vertical velocity,
and the global animation timer. Walking no longer resets to idle every few
simulation frames.

## Visual integration

The normal fighting game uses a colour-graded sunset street stage. The giant
game uses a dusk harbour and city stage, with scale, ground line, lighting,
and cool/warm grading matched between stage and characters.

The giant game contains:

- Ultra Nova versus Magma Rex;
- the same movement, jump, crouch, punch, kick, hit, KO, timer, health, and AI
  loop as the normal fighter;
- cyan energy-beam and orange kaiju-blast special effects;
- a KOF-style HUD and round presentation;
- return-to-menu support.

## Build and validation

Main binary:

- path: `software/game_console/build/game_console.bin`
- size: 5,261,860 bytes
- SHA-256: `1e1ee1096db0b9b0c789a1a65be090df971d79902cf2d6c652f978164eb03f3e`

ELF SHA-256:

`bb1d6a505b3538db97abb8f3ce75660ad20fd6bef4c1e3766a87577823e4516e`

Host validation passed with `-Wall -Wextra -Werror`, the complete built-in
game-console self-test, and FSPR validation for all 64 animation frames.

Real-board JTAG validation:

- Fighter: `FIGHTER97_V2_HARDWARE_PASS`
- Fighter sample: frames 537 -> 593, GPU frames 3379 -> 3598, fault 0
- Ultra: `ULTRAMAN_V2_HARDWARE_PASS`
- Ultra sample: frames 377 -> 437, GPU frames 10354 -> 10595, fault 0
- both games successfully returned to menu

The hardware test injects menu navigation and action inputs through JTAG,
checks game-specific mailbox magic, verifies frame progress and a zero GPU
fault register, then holds the exit action and checks the menu mailbox.

## Relevant files

- `software/game_console/game_console.c`
- `scripts/build_game_console.sh`
- `tools/build_fighter97_assets.py`
- `tools/validate_fspr.py`
- `scripts/jtag_test_fighter97_v2.cfg`
- `scripts/jtag_test_ultraman_v2.cfg`
- `art/fighter97_v2/`
- `art/ultraman_v2/`

## Controls

The existing console input mapping is retained. Movement selects walking,
jumping, and crouching poses; the normal attack buttons select punch and kick;
the special input selects the projectile/beam action. The console's standard
long-hold exit gesture returns either game to the menu.

