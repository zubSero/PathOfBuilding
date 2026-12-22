# Regression and interaction records

[Verification index](README.md) · [Calculation records](calculations.md) · [Screenshots](screens.md)

## Reproduction path

The first comparison was against an unmodified PR head because upstream `dev` did not contain Auto-configure. The independent manual calculations ran on upstream. On each export the test loaded the file, retained the active set, created or updated each activity from the same manual base, read the native modifiers, opened Details, edited values, saved and reloaded. The initial import and a later update are separate observations.

The source of the first failure was a mismatch between a stored rotation choice and the choice used in calculations. The first comparison of detection paths passed even though the final setup omitted effects. Later checks inspected both proposal selection and effective values. The control builds use the independent calculation path described in the [field notes](calculations.md).

### Actions in the Windows client

| Starting point | Action | Observed result |
|---|---|---|
| Manual configuration, Boss fight already selected | Click **Set up my build** once. | A separate Boss fight set opens. |
| Manual configuration, Mapping wanted | Select Mapping and click **Set up my build**. | The manual set stays active until the click, even when a Mapping set already exists. |
| Generated set | Choose the other activity. | PoB opens or creates that activity. Switching back reuses the set. |
| Generated set with an edit | Change Rage to 7, then click **Update setup**. | The edit survives. An unchanged update adds no undo step. |
| Generated set with an edit | Open **Details**, choose **Reset edits** and cancel. Then confirm deliberately. | Cancellation keeps the edit. Confirmation restores the current estimate, 16 in this example. The other sets are left alone. |
| Generated set | Click **Use manual**. | The original manual configuration is active in one click. Both generated sets remain saved. |
| Imported setup with different preferences | Open it, then request an update. | Opening preserves the saved state. The first update offers the saved settings or the user's own settings without rewriting global preferences. |

One dropdown selection usually takes two mouse clicks. The counts above record the interaction path. They do not measure how readily a new player discovers it.

## Failure and control cases

| Area | Earlier observation | Result on the updated PR |
|---|---|---|
| [Cooldown choices](results/comparison/aa575ff22-bypass.txt) | An enabled default could remove the natural cooldown and put independent events on hold. | [Flicker Strike](https://poedb.tw/us/Flicker_Strike), [Vigilant Strike](https://poedb.tw/us/Vigilant_Strike) and [Consecrated Path of Endurance](https://poedb.tw/us/Consecrated_Path_of_Endurance) used natural cooldowns of 2.013, 4.026 and 2.013 seconds in the tested builds. These survived reload. A player override stayed in place. [Measurements](results/current/bypass.txt) |
| [Charge sources](results/comparison/aa575ff22-combat.txt) | Two sources produced 2.00 per second at one kill per second and 2.33 per second at 1.33 hits per second. | Independent hit and kill limits gave 1.00 and 1.33 per second. Incoming blocks remained separate. [Measurements](results/current/combat.txt) |
| [Changed enemy and custom modifiers](results/comparison/aa575ff22-overrides.txt) | A change to Pinnacle kept a 50% Shock estimate. A temporary 100% less Damage modifier still left the old suggestion. | The new scan gave 35% and then no derived Shock, including after reload. [Measurements](results/current/overrides.txt) |
| [Outdated sources and failure during reset](results/comparison/aa575ff22-lifecycle.txt) | A scan could survive a skill part change. An unsuccessful reset could lose the baseline, changing a player edit of 7 to 12 on retry. | Earlier scans were rejected. A retry kept 7 and the edited checkbox. A burst of changes produced one new scan after settling. [Measurements](results/current/lifecycle.txt) |
| [Two generated sets for the same activity](results/comparison/aa575ff22-duplicates.txt) | Resetting set 3 could change set 2. A missing parent let other parts of a selection through. | Reset addressed the active set. Invalid selections were rejected as a unit. Cancellation and undo preserved the other set. [Measurements](results/current/duplicates.txt) |
| [Saved values](results/comparison/aa575ff22-saved-values.txt) | An explicit [Blood Stance](https://poedb.tw/us/Blood_and_Sand) disappeared on reload in both activities of two bundled builds. [Four mismatches](results/comparison/aa575ff22-matrix.txt) | The four mismatches disappeared. Explicit false, a cleared input and an explicit average choice also survived. [Values](results/current/saved-values.txt) · [Build matrix](results/current/matrix.txt) |
| [Disabled parents](results/comparison/aa575ff22-dependencies.txt) | Generated Shock, Chill and Frenzy values of 50%, 30% and three charges remained after disabling the parent. | The estimate became inactive and cleared on update. Explicit edits of 22%, 17% and two charges were kept. [Measurements](results/current/dependencies.txt) |
| [Undo after an edit](results/comparison/early-history.txt) | Undo could turn an old estimate of 50% into a player override. A later Pinnacle scan kept 50%. | Undo restored the corresponding baseline. The next scan used 35%. [History](results/current/history.txt) · [Gear changes](results/current/gear-undo.txt) |
| [Equal values](results/comparison/early-pinned-edits.txt) | Reset could be missing from undo when the estimate happened to equal the edit. | Reset was reversible even in that case. Its effect on future updates was preserved. [History](results/current/pinned-edits.txt) |
| [Cached explanation](results/comparison/early-details-refresh.txt) | Details could still explain the previous enemy. A removed source could disappear from the list of changes. | Reopening Details showed current values alongside the newly suggested ones. The saved set itself did not change. [Measurements](results/current/details-refresh.txt) |
| [Advanced scan](results/comparison/aa575ff22-advanced-scan.txt) | A scan from the manual set could start on the wrong activity. One charge estimate occupied two review choices. | The selected activity carried through. Mapping had 13 review rows, down from 15. One choice changed both charge fields with one undo step. A failed rescan disabled Apply. [Measurements](results/current/advanced-scan.txt) |
| [Default Attack](results/comparison/early-default-attack.txt) | A group containing only supports could show a success message with the skill name dropped at 320 pixels. | The message identified Default Attack. An unusable main skill got its own warning. A working aura was unaffected. [Nine cases](results/current/default-attack.txt) · [Additional skills](results/current/skills.txt) |

## What the scanner could and could not infer

- The [rotation checks](results/current/rotation.txt) covered 36 input combinations across eight modes. The tests compared missing, explicit and invalid values, then disabled sources. [Cold Snap](https://poedb.tw/us/Cold_Snap) and [Unleash](https://poedb.tw/us/Unleash_Support) can have an implicit off value. A Repeat mode of `NONE` or `FINAL_DPS` did not establish an average cycle. Unrecognized modes were isolated for scanning. Native calculations on arbitrary corrupt imports remain outside this check.
- [Removing four supports](results/current/removed-supports.txt) invalidated old results. Removing [Impending Doom](https://poedb.tw/us/Impending_Doom_Support) restored [Temporal Chains](https://poedb.tw/us/Temporal_Chains) as the main skill. The [Doom Blast test](results/current/doom-blast.txt) verified the actual triggered skill and links. Its observed rates were 0.0851/s on expiry, 2/s on replacement, 0.6667/s with [Hexblast](https://poedb.tw/us/Hexblast) and 2/s with [Vixen's Entrapment](https://poedb.tw/us/Vixens_Entrapment). The gloves triggered Enfeeble and Despair in that case. A missing alternative source fell back to expiration.
- For an uncertain cooldown, independent blocks, suppression and configured personal Mapping kills could be evaluated. Hit frequency and charge spending remained coupled to the choice. Two 75% block sources were capped together. At two incoming attempts per second the examples produced 1.00/s for attacks and 0.40/s for spells. Mixed hit and block examples produced 2.08 and 1.63/s. The controls included minimum two, minimum equal to maximum three, maximum zero, loss at maximum and [Discharge](https://poedb.tw/us/Discharge).
- Personal charges were absent in the chosen minion, totem, mine and trap examples. Self-used and triggered Fireball produced them. Mutually exclusive phases could not be applied together. An already enabled manual parent permitted a separately approved magnitude. See the [actor and dependency checks](results/current/combat.txt).
- In the [parser control](results/current/parser.txt), disabling only the trigger helper in the temporary test process took Withered from two proposed stacks to no proposal. The Frenzy estimate from block stayed at three. Restoring the helper restored the first proposal. This checks the scope of the [earlier ModParser work](https://github.com/zubSero/PathOfBuilding/commit/fde49a402e84c5f1c4a38cf265abacd9c55a747d). Direct wording checks remain for personal charge and Rage sources. New wording or extra conditions may need specific support.
- The [marker control](results/current/markers.txt) distinguished 16 Rage from the player's 7 and an orphaned charge count. The [two-base test](results/current/manual-sets.txt) retained six sets and distinct edits of 8 and 9 across three reloads. A copy remained independent. Deleting one manual set left the other links intact. Disabling Auto-configure hid its controls and produced zero scans in that run.

## Screen sizes and input

On 20 panel widths from 320 to 1,280, seven states were exercised with native font widths. The two runs measured 706 and 660 visible control rectangles. No overlap, hidden critical status or clipped control text was found in the tested setup row. In five dialogs at nine logical resolutions, 13 of 45 earlier checks crossed a screen edge. On the updated PR all 45 fit. Tested logical screen sizes ranged from 632 × 480 to 1,920 × 1,080. The native enemy dropdown can still shorten its long label. Details shows the full target.

[Earlier bounds](results/comparison/early-dialogs.txt) · [Updated bounds](results/current/dialogs.txt) · [Earlier Escape behavior](results/comparison/early-keyboard.txt) · [Keyboard and mouse events](results/current/keyboard.txt)

At 632 × 480, Space selected both parts of the charge estimate. Escape dismissed the focused list without applying it. A click on Apply produced a single undo step. Enter did not confirm a destructive reset. Both cancellation and deliberate confirmation were exercised. The checks cover the sampled fonts, widths and states. They cannot establish usability at every display scaling factor.

## Timing observations

These are Windows headless measurements from three alternating rounds per revision, with seven drafts and five button measurements per round. Each button measurement included one calculation frame. The figures are medians of the three round medians. The heavier example added 14 skill groups to export A. [All 60 rows](results/timings.tsv)

| Example | Draft at aa575ff22 | Draft at a29d136de | Button at aa575ff22 | Button at a29d136de | Slowest individual button measurement at a29d136de |
|---|---:|---:|---:|---:|---:|
| A | 44 ms | 45 ms | 53 ms | 57 ms | 163 ms |
| 22 skill groups | 96 ms | 101 ms | 111 ms | 129 ms | 179 ms |

The benchmark predates the last change to the Default Attack message. The three heavier button medians varied between 100 and 135 ms. The synchronous action can cause a short pause. Cached Details took at most 1 ms and 100 unchanged refreshes in each round triggered no fresh direct scans. The incremental marker check targeted 8 ms per slice. The two examples took 7–8 and 22–23 slices respectively, with peaks of 12 and 19 ms at the boundaries between stages. These are headless timing observations from the harness using `os.clock`. They do not predict frame rate or establish a fixed cost for any single change.
