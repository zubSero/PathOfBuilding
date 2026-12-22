# Calibration against the two exports

[All verification records](README.md) · [Per-setting table](results/settings.tsv) · [Regression checks](checks.md) · [Screenshots](screens.md)

## Reading the numbers

The manual import A opened at 122,740,017 combined DPS. In B, the manual set gave 75,465,562. Its saved Mapping and Boss fight sets both gave 60,372,450. Loading B retained the active Mapping set and the saved values. The numbers below are for a fresh setup or an explicit update.

The [field table](results/settings.tsv) has 17 settings × two activities × two imports. Each row gives the input inherited from the manual set, the proposed value and selection, whether approval was required, what the application step wrote, the draft input and placeholder, the scan's reasoning, the displayed result and a manual comparison. A target chosen when creating a draft can be present without a separate write in `applySelected`. A `nil` input is absent. A `false` input explicitly turns an option off. PoB may calculate an effect independently.

| Measurement | Export A | Export B |
|---|---|---|
| Suggested, selected and applied inputs | [Trace A](results/current/traces-A.txt) | [Trace B](results/current/traces-B.txt) |
| Active modifiers and sources | [Native A](results/current/native-A.txt) | [Native B](results/current/native-B.txt) |
| What Details shows | [Details A](results/current/details-A.txt) | [Details B](results/current/details-B.txt) |
| When a curse needs a visible row | [A](results/current/curse-visibility-A.txt) | [B](results/current/curse-visibility-B.txt) |
| Controls constructed directly on upstream dev | [Manual A](results/comparison/dev-manual-A.txt) | [Manual B](results/comparison/dev-manual-B.txt) |

## What explains the gap

| Input | Observation in this character |
|---|---|
| Rotation | Both exports had the [Ruthless](https://poedb.tw/us/Ruthless_Support) mode unset and [Multistrike](https://poedb.tw/us/Multistrike_Support) on Average. The first PR build treated an implicit average as a conflict. The [first replay](results/comparison/f38f26012-first-replay.txt) compared 648 proposals with zero lost selections and still failed its final state check. Too many proposals had been held back earlier. |
| Enemy | The manual set said No. Mapping kept a regular enemy. Boss fight now uses the native default for that case, here Pinnacle. A specific boss tier or an edit on the generated set is preserved. At the previous head, Boss fight gave 104,789,332 with no kills. Switching only the enemy to Pinnacle gave 78,439,662. Recalculating Shock brought it to 70,595,696. |
| [Shock](https://poedb.tw/us/Shock) | Both manual inputs had 25%. From the main skill's hits, the estimates were 50% against the regular enemy and 35% against Pinnacle. The scan estimated about 6.5 and 6.2 applications respectively in 2.2 seconds. Turning off the parent suppressed generation of a new magnitude. |
| Blocked Recently | At one incoming attempt per second and an equal attack and spell split, the character's 65% and 58% block chances gave 0.615 expected blocks per second. The setup enabled Blocked Recently for both activities. |
| Killed Recently | One assumed personal kill per second gave four events in the Mapping window. Boss fight used zero. |
| [Frenzy Charges](https://poedb.tw/us/Frenzy_charge) | [Swagger](https://poedb.tw/us/Swagger) contributed 25% chance per block. In four seconds, 0.615 × 0.25 × 4 gave about 0.62 expected events. Three were needed for automatic selection under the tested settings. The checkbox and estimate of one were offered together for review. A manually enabled box with no count used four. [Savagery](https://poedb.tw/us/Savagery) raised the limit without establishing uptime. |
| [Rage](https://poedb.tw/us/Rage) | The chest gave two per melee hit with a 0.50 s interval. Four per second over four seconds gave 16. The manual 55 was capped at 30 by this calculation. A separate edit to 7 survived update, save and reload. |
| [Lightning Exposure](https://poedb.tw/us/Exposure) | The gloves supplied −11. The generic checkbox supplied −10. Removing that checkbox alone did not remove the stronger source. With [Conductivity](https://poedb.tw/us/Conductivity) at −36 the measured lightning resistances were −47 and 3. |
| [Onslaught](https://poedb.tw/us/Onslaught) | The boots gave a 12% chance for four seconds on kill. At the assumed Mapping rate that is 0.48 expected applications in four seconds. The scanner left the checkbox clear. PoB still activated the boots via Killed Recently for Mapping. Details now reports that separately as Calculated. |
| Fortified | The secondary Whirling Blades link to [Fortify Support](https://poedb.tw/us/Fortify_Support) was found. The player would still have to confirm use of that skill. The setup left Fortified off. |
| Life, leech and Chill | Full Life and Leeching were active in the native calculation with the boxes clear. [Frostblink](https://poedb.tw/us/Frostblink) supplied the separate Chill condition. The [previous Details trace](results/comparison/early-details.txt) illustrates why the effective state matters. |
| Curse visibility | Cursed was active with no separate relevant setting in the original sample. Adding a temporary modifier for damage against cursed enemies exposed an Active / Calculated row. Removing it restored the previous display and damage. The `UNLISTED` diagnostic row in the original sample records that filtering. |
| Progression | Both pantheons were retained. The usual setup estimated Endgame and −60% resistances. With every assumption held for approval, a separate test retained a manual penalty of zero. |

## One change per run

Each row starts again from the explicit manual control. Values show rounded combined DPS except for the last row, which uses total effective hit pool. These differences cannot be added together.

| Single change | Mapping | Pinnacle |
|---|---:|---:|
| Control | 109,462,212 | 70,595,696 |
| Set Shock to 25% | 91,218,510 | 65,366,385 |
| Enter 55 Rage, effective 30 | 122,976,025 | 79,311,188 |
| Enable Frenzy with an empty count, effective four | 131,232,952 | 84,848,546 |
| Enable Onslaught manually | 109,462,212 | 73,743,776 |
| Invert Killed Recently | 104,789,332 | 73,743,776 |
| Turn Fortified on, total EHP | 199,611 → 249,508 | 458,448 → 573,241 |

To repeat the two reference calculations on this character in a clean config set, keep the same items, passives, skills, pantheons, level and progression. Enable Blocked Recently, Lightning Exposure and Shock. Set Rage to 16. For Mapping choose No as the boss setting, enable Killed Recently and use 50% Shock. For Boss fight choose Pinnacle, leave Killed Recently off and use 35% Shock. Leave Frenzy, Fortified, Onslaught, Full Life and Leeching unforced. The controls compare the same character with the same explicit inputs. Another character can have different estimates.
