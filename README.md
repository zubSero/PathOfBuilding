# Auto-configure verification records

Results for [Path of Building #10585](https://github.com/PathOfBuildingCommunity/PathOfBuilding/pull/10585), recorded 21–22 December 2026. The tested PR head was [e57bbf622](https://github.com/zubSero/PathOfBuilding/commit/e57bbf622945cb8367d9910881f512e66f02841b). The comparison with upstream used [440bbac6f](https://github.com/PathOfBuildingCommunity/PathOfBuilding/commit/440bbac6f362c08eaa53d3488f64f2a9e95ee645).

[Calculation records](calculations.md) · [Interaction and regression checks](checks.md) · [Screenshot gallery](screens.md) · [68 field comparisons](results/settings.tsv) · [Timing samples](results/timings.tsv)

## The two imports

The exports describe the same [Dual Strike of Ambidexterity](https://poedb.tw/us/Dual_Strike_of_Ambidexterity) character. One contained a manual configuration. The other included saved Mapping and Boss fight sets with Mapping active. They were useful for separating the values already in the file from the ones written by an update. They count as one character example.

| Combined DPS, rounded | Mapping | Boss fight | Replay records |
|---|---:|---:|---|
| Original PR, `f38f26012` | 60,372,450 | 60,372,450 | [A](results/comparison/f38f26012-trace-A.txt) · [B](results/comparison/f38f26012-trace-B.txt) |
| Previous PR head, `aa575ff22` | 109,462,212 | 104,789,332 | [A](results/comparison/aa575ff22-trace-A.txt) · [B](results/comparison/aa575ff22-trace-B.txt) |
| Updated PR, `e57bbf622` | **109,462,212** | **70,595,696** | [A](results/current/traces-A.txt) · [B](results/current/traces-B.txt) |
| Separate manual controls on upstream `dev` | 109,462,212 | 70,595,696 | [A](results/comparison/dev-manual-A.txt) · [B](results/comparison/dev-manual-B.txt) |

Both exports produced the same Mapping and Boss fight results after setup. Simply opening the saved set left its stored values alone. The reference controls were created separately and given the same explicit inputs. Matching them checks what PoB calculates for those inputs. It cannot establish how often buffs are up in play.

**Boss fight at `aa575ff22`** · The underlying enemy selection was still No. Details showed 50% Shock.

![The earlier Boss fight details list with 50% Shock](images/previous-boss-focus.png)

**Boss fight at `e57bbf622`** · The target is visible in Details. The estimate for this character against Pinnacle is 35%.

![The new Boss fight details list with Pinnacle and 35% Shock](images/boss-focus.png)

## Test runs

| Run | Result | Record |
|---|---|---|
| Windows, ConfigAuto and ConfigTab | 78 passed | [Focused output](results/windows-focused.txt) |
| Windows, full suite | 982 passed, 0 failures, 0 errors, 0 pending | [Full output](results/windows-full.txt) |
| GitHub Actions, Ubuntu, same PR head | 982 passed, 0 failures, 0 errors, 0 pending | [Run Tests](https://github.com/PathOfBuildingCommunity/PathOfBuilding/actions/runs/51011971763/job/157490296889) |
| ModCache and spelling | Both passed | [ModCache](https://github.com/PathOfBuildingCommunity/PathOfBuilding/actions/runs/51011971763/job/157490296095) · [Spell Checker](https://github.com/PathOfBuildingCommunity/PathOfBuilding/actions/runs/51011971615/job/157490295864) · [Commit IDs](results/checks.tsv) |
| Two exports | 72 scenarios, 1,392 comparisons | [Import and UI replay](results/export-replay.txt) |
| 20 constructed examples and 5 bundled builds | 200 scenarios, 1,200 comparisons | [Build matrix](results/current/matrix.txt) |
| Initial configuration | 508 supported settings out of 594 inventory entries matched a fresh native set on input and placeholder | [Inventory and build matrix](results/current/matrix.txt) |
| Layout | 706 control rectangles with a long skill name, another 660 with Default Attack. All 45 dialog checks fit. | [Long skill](results/layout-long-skill.txt) · [Default Attack](results/layout-default-attack.txt) · [Dialogs](results/current/dialogs.txt) |

The 78 focused tests are also part of the full suite. The 2,592 comparisons check direct and incremental proposals, including value, selection and review state. No selected proposal was lost in the measured matrices. Both paths share rules. The independent manual controls above were needed to catch the wrong target. The separate diagnostic runs used 27 scripts across 31 output files, including repeated runs on the two imports. The [code comparison](https://github.com/zubSero/PathOfBuilding/compare/aa575ff228abd9734645e569036331a16d9be538...e57bbf622945cb8367d9910881f512e66f02841b) covers the 20 follow-up commits in six files.

The Windows runner deliberately triggered a scan failure during a reset test. It also logged authentication errors in unrelated tests. This run establishes no claim about online sign-in. Local Linux tooling was unavailable. The Linux result above comes from the actual PR workflow.

## Reading these records

Each screenshot is a crop of the PoB Windows runtime captured on a private desktop. The same recipe was used within each comparison. No build XML, local paths, handoff files or personal account data are included. A and B label the two inputs. The files under [comparison](results/comparison) include earlier runs that deliberately reproduce failures. Files prefixed with `early-` isolate the state before one particular correction during the audit. An `AUDIT PASS` line marks a diagnostic that ran to completion. The individual rows determine whether a behavior passed or failed, including on earlier revisions.

The public files are a verification record for reviewers. The code and the regression tests stay on the [PR branch](https://github.com/zubSero/PathOfBuilding/tree/e57bbf622945cb8367d9910881f512e66f02841b). Measurements used PoB's own calculations and rendered controls. No independent player usability study or in-game uptime measurement was performed.
