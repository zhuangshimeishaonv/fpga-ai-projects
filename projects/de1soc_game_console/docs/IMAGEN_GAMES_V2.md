# Imagen Games V2

## Result

Mushroom Quest and Nova Grand Prix no longer use the temporary procedural
character, enemy, vehicle, or background art. Their production visuals are
generated with the built-in Imagen path and stored with the project.

## Source assets

`art/imagen_games_v2/source/` contains:

- `mushroom_stage_imagen.png`
- `mushroom_hero_sheet_imagen.png`
- `mushroom_enemy_sheet_imagen.png`
- `grand_prix_stage_imagen.png`
- `grand_prix_cars_sheet_imagen.png`

The platform stage prompt requested a polished original 2.5D fantasy kingdom,
clear side-on play space, detailed castle/mountain/mushroom scenery, warm
morning lighting, no characters, text, logos, or copyrighted assets.

The adult hero prompt requested an exact 4x4 sheet containing idle, run, jump,
land, stomp, hit, victory, skid, and tired poses on a flat green chroma key.

The enemy prompt requested an exact 4x4 sheet of original mushroom-forest
creatures with walk, alert, charge, hop, stomped, dizzy, recovery, and colour
variants on the same removable key.

The racing stage prompt requested a vehicle-free, one-point-perspective coastal
mountain circuit with detailed asphalt, curbs, grandstands, landscape, and
clear HUD corners.

The car prompt requested an exact 4x4 sheet: eight steering/action poses for
the orange/cyan player kart and eight distinctly coloured rival cars, all
rear/chase-camera views on a flat green chroma key.

All prompts explicitly prohibited text, labels, logos, watermarks, cropped
subjects, touching cells, and extra bodies/vehicles.

## Deterministic conversion

`tools/build_imagen_game_assets.py` performs:

1. colour and contrast normalization;
2. 640x480 Lanczos stage conversion;
3. little-endian RGB565 packing;
4. green-key subject extraction;
5. largest-connected-subject isolation per 4x4 cell;
6. nearest-neighbour sprite sizing;
7. ARGB1555 FSPR packing with bottom-centre anchors.

`tools/validate_fspr.py` passed all 48 generated sprite frames:

- 16 hero frames;
- 16 enemy frames;
- 16 vehicle frames.

Every packed frame contains exactly one alpha-connected subject, preventing
neighbouring-pose fragments from reappearing.

## Runtime integration

- The platformer copies the Imagen RGB565 stage, draws Imagen hero animation
  based on idle/run/jump/hit state, and draws animated Imagen enemies.
- Grand Prix copies the Imagen track plate and draws depth-scaled Imagen rival
  cars plus steering/boost variants of the player kart.
- Menu preview cards use the same production assets.
- Obsolete procedural hero and enemy functions were deleted.
- The old Turbo Kart art path remains unchanged.

## Verification

Host:

- target and preview builds passed `-Wall -Wextra -Werror`;
- complete ten-game software regression passed;
- platform and Grand Prix each passed deterministic 48-frame execution;
- Escape immediate exit and board-chord hold exit both passed;
- all Imagen FSPR resources passed component validation.

Real DE1-SoC:

- platform frames: 805 -> 823, GPU fault 0;
- Grand Prix frames: 876 -> 909, GPU fault 0;
- both games exited to the menu;
- Ultra Escape regression also passed;
- final marker: `ESC_PLATFORM_RACER_HARDWARE_PASS`.

## Release artifact

- binary size: 6,868,308 bytes
- binary SHA-256:
  `ada76b0d13c1fab5e877baa8d7d9e8f207a31677c9f710323741fea54e194f90`
- ELF SHA-256:
  `2a1ea754ebf760e5f0793dc2ca92853fc218bf20137096b7134dd01ec6fc3e61`

