Third-party code from `alexed1/LightningFlowComponents` (Flow Screen Components Base Pack): the Lightning
components that draw the Flow Builder property panel for Stash. BSD 3-clause; the licence text must ship with this code.

Changes: `fsc_flowBanner`, `fsc_flowCheckbox`, `fsc_flowCombobox` and `fsc_flowComboboxUtils` are renamed to
`stashFlow...`, so installing Stash never touches an org's own copy of the base pack. `stashFlowCombobox` calls
`StashFieldList` instead of the Flow Actions Base Pack.

To scan only Stash's own code, point Code Analyzer at `force-app/main`.
