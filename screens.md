# Windows screenshots

[Verification index](README.md) · [Calculation records](calculations.md) · [Interaction checks](checks.md)

All images are crops from the Windows PoB renderer. Comparisons use the same build, activity and viewport. The short Details crops use the same offset from the dialog title because the taller dialog is centered higher. The panel-width checks constrain the configuration panel. The small dialog checks use a logical 640 × 480 window.

## Finding the way back

**First import** · Boss fight is selected. The original configuration is still active.

![First import with the manual set active](images/first-import.png)

**Original PR, f38f26012** · The main action disappeared after choosing Mapping.

![Original Mapping toolbar](images/original-mapping.png)

**Previous PR head, aa575ff22** · Update setup was available, but returning to the manual set took a trip through Details.

![Previous Mapping toolbar](images/previous-mapping.png)

**Updated PR, e57bbf622** · Use manual is now next to Details. The selected activity and set use the same name.

![Mapping with Update setup, Details and Use manual](images/mapping.png)

**Switching activities** · Choosing Boss fight opens its own set.

![Boss fight selected from the Mapping set](images/switch-activity.png)

**Back to manual** · Default is active again. Choosing the next activity does not overwrite the manual set.

![Default after using Use manual](images/back-to-manual.png)

## Checking the target

**Boss fight from a manual set** · A separate set remains available even when the previous activity was never opened.

![Boss fight directly from the manual set](images/boss.png)

**Previous Boss fight target** · The manual choice of No was retained.

![Enemy stats with Is the enemy a Boss set to No](images/previous-boss-enemy.png)

**Updated Boss fight target** · PoB applies the native Pinnacle preset here. The full name and estimate are visible in Details.

![Native boss setting and resistance values](images/boss-enemy.png)

**Previous Details** · The first line gave a 50% Shock estimate without naming the target.

![Previous Boss fight estimate](images/previous-boss-focus.png)

**Updated Details** · The target appears above the revised 35% Shock estimate.

![Pinnacle alongside the new Shock estimate](images/boss-focus.png)

**Full earlier dialog** · A reset action was visible even before the first edit.

![Earlier detail list and reset action](images/previous-boss-details.png)

**Full updated dialog** · Calculated effects are separate from choices left off. This set has no local edits.

![Current Boss fight detail list](images/boss-details.png)

**Mapping on the same character** · Regular enemies, 50% Shock and Killed Recently. Onslaught is active through the native calculation.

![Mapping details showing the regular target and calculated states](images/mapping-details.png)

**Original PR** · In the earlier failed run the rotation check left most effects out.

![Original PR showing multiple settings left out](images/original-details.png)

## Saved sets and corrections

**Opening a saved setup** · Saved Mapping stays active until an update is requested.

![Saved Mapping setup](images/saved.png)

**Checking a saved setup** · Details flags differences without writing them back.

![Outdated values highlighted in the saved setup](images/saved-details.png)

**Player edits** · Edited rows appear at the top. Reset edits becomes available.

![Two edited values and the reset action](images/edited-details.png)

**Confirmation** · The dialog names the activity and explains which sets will stay unchanged.

![Reset Mapping edits confirmation](images/reset-confirmation.png)

**Different settings in a shared build** · The first update offers the build's settings or the user's own.

![Choice between saved and local preferences](images/preferences.png)

**Failed check of a saved setup** · An injected scan error leaves the saved values accessible.

![Error message on the saved configuration](images/saved-error.png)

## Explanations next to the controls

**Markers** · The setup row and the individual controls use the same settings.

![Rage and recent-event controls](images/markers.png)

**Shock and Exposure** · Checkbox, magnitude and exposure remain individually inspectable.

![Shock and Lightning Exposure indicators](images/shock.png)

**Rage** · The player's 7 is compared with the estimated 16.

![Rage tooltip with current and suggested values](images/rage-tooltip.png)

**Frenzy** · With the box enabled manually and no count, the tooltip contrasts the four charges used by PoB with the expected events from Swagger.

![Frenzy tooltip with source, probability and event threshold](images/frenzy-tooltip.png)

**Shock** · Hovering the magnitude explains the source and duration of the estimate.

![Shock tooltip naming the main skill](images/shock-tooltip.png)

## Narrow screens

**Earlier failure at a 480 pixel panel width** · The status was missing after the deliberately failed scan.

![Previous small panel with no visible error](images/previous-error.png)

**Updated failure at the same width** · A second line carries the error. Default is still active.

![Second row with Setup failed and Try again](images/error.png)

**Earlier Advanced scan at 640 × 480** · Parts of the controls fell outside the logical screen.

![Previous Advanced scan with clipped actions](images/previous-advanced.png)

**Updated Advanced scan at 640 × 480** · The full action row fits.

![Advanced scan with all actions visible](images/advanced.png)

**Full scan** · The list can scroll while its controls stay reachable.

![Full scan at 640 by 480](images/full-scan.png)

**Other settings** · The final actions stay in the window.

![Other settings at 640 by 480](images/other-settings.png)

**Long name** · The wide row has room for the name of the main skill.

![Consecrated Path of Endurance in the status row](images/long-skill.png)

**Same skill at 400 pixels** · The optional name gives way to the setup status.

![Long skill in a narrow panel](images/long-skill-400.png)

## No usable main skill

**No gem, before setup** · The original manual configuration is available.

![The empty build's initial setup row](images/empty.png)

**No gem, after setup** · The message identifies Default Attack and suggests adding a gem.

![Default Attack warning with no skill gems](images/empty-setup.png)

**Disabled main skill** · The message points to Skills and Items.

![Disabled main skill warning](images/disabled-skill.png)

**Support-only main group at a29d136de** · The status still presented the fallback as an ordinary setup.

![Older full width status on a support-only main group](images/previous-default-attack.png)

**Same group at e57bbf622** · The message asks the player to check the main skill.

![Full width Default Attack message](images/default-attack.png)

**Same earlier case at 320 pixels** · Only Setup applied remained visible.

![Previous short success message](images/previous-default-attack-320.png)

**Same updated case at 320 pixels** · Default Attack stays visible.

![Short Default Attack warning](images/default-attack-320.png)
