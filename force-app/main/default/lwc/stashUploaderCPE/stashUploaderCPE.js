import { api, track, LightningElement } from 'lwc';

const CHANGE = 'configuration_editor_input_value_changed';
const BASIC = [
    {
        "name": "required",
        "label": "Require a file upload",
        "kind": "checkbox",
        "help": "Blocks Next/Finish until at least one file is uploaded and shows a red asterisk."
    },
    {
        "name": "requiredMessage",
        "label": "Required message",
        "kind": "text",
        "help": "Shown when someone tries to continue without uploading. Blank uses a default message.",
        "showIf": "required",
        "filterType": "String"
    },
    {
        "name": "minFiles",
        "label": "Minimum files required",
        "kind": "number",
        "help": "Next is blocked until this many files are uploaded. 0 makes uploading optional."
    },
    {
        "name": "label",
        "label": "Title",
        "kind": "text",
        "help": "The heading shown on the uploader. Default: Upload files.",
        "filterType": "String"
    },
    {
        "name": "subtitle",
        "label": "Subtitle",
        "kind": "text",
        "help": "Small text under the title.",
        "filterType": "String"
    },
    {
        "name": "profile",
        "label": "Stash profile",
        "kind": "text",
        "help": "DeveloperName of a Stash Profile. Leave blank to use the site API name, then Default.",
        "filterType": "String"
    },
    {
        "name": "recordId",
        "label": "Record Id",
        "kind": "text",
        "help": "Optional. Attach files to this record right away. Leave blank to attach later with the Stash: Attach Uploads to Record action."
    },
    {
        "name": "boxId",
        "label": "Box name",
        "kind": "text",
        "help": "Give each upload box on a screen its own name, like proofs or photos. Boxes with different names never show each other's earlier files.",
        "filterType": "String"
    },
    {
        "name": "allowedExtensionsOverride",
        "label": "Allowed file types (this box)",
        "kind": "text",
        "help": "Optional, like pdf,png. Narrows the profile's allowed types. Cannot add types the profile does not allow.",
        "filterType": "String"
    }
];
const ADVANCED = [
    {
        "name": "maxFilesOverride",
        "label": "Max files (this box)",
        "kind": "number",
        "help": "Optional. Can only lower the profile's limit."
    },
    {
        "name": "recordKey",
        "label": "Record key",
        "kind": "text",
        "help": "Secret for the record, when the profile sets a Record Key Field. Pass it from the flow, for example the project's upload key field.",
        "filterType": "String"
    },
    {
        "name": "nameVariables",
        "label": "File name variables",
        "kind": "text",
        "help": "Values for {var.Key} in the profile's file name template, like Project=Apollo;Region=West.",
        "filterType": "String"
    },
    {
        "name": "accentColor",
        "label": "Accent color (hex)",
        "kind": "text",
        "help": "Button and highlight color, like #0B5CAB.",
        "filterType": "String"
    },
    {
        "name": "customCss",
        "label": "Custom CSS",
        "kind": "text",
        "help": "Your own CSS rules for this uploader.",
        "filterType": "String"
    },
    {
        "name": "classicButton",
        "label": "Show Salesforce upload button",
        "kind": "checkbox",
        "help": "Turn on if the drag and drop area does not respond on your site."
    },
    {
        "name": "showDebugPanel",
        "label": "Show debug panel",
        "kind": "checkbox",
        "help": "Shows the event log and diagnostics under the uploader. Leave off for visitors."
    }
];

const isOn = (v) => v === true || v === 'true' || v === 'CB_TRUE' || v === '$GlobalConstant.True';

export default class StashUploaderCPE extends LightningElement {
    @api automaticOutputVariables;
    @api builderContext = {};
    @track values = {};
    _inputVariables = [];

    @api
    get inputVariables() {
        return this._inputVariables;
    }
    set inputVariables(list) {
        this._inputVariables = list || [];
        const next = {};
        this._inputVariables.forEach((p) => {
            if (p.name) {
                next[p.name] = p.value;
            }
        });
        this.values = next;
    }

    @api genericTypeMappings;

    @api
    validate() {
        const problems = [];
        this.template.querySelectorAll('c-stash-flow-combobox').forEach((c) => {
            if (!c.reportValidity()) {
                problems.push({ key: c.name || 'Error_' + problems.length, errorString: 'This field has an error (missing or invalid entry)' });
            }
        });
        return problems;
    }

    get basicFields() {
        return this.build(BASIC);
    }
    get advancedFields() {
        return this.build(ADVANCED);
    }
    get basicHelp() {
        return this.helpOf(BASIC);
    }
    get advancedHelp() {
        return this.helpOf(ADVANCED);
    }

    build(defs) {
        return defs
            .filter((d) => !d.showIf || isOn(this.values[d.showIf]))
            .map((d) => ({
                name: d.name,
                label: d.label,
                help: d.help,
                filterType: d.filterType,
                isCheckbox: d.kind === 'checkbox',
                isText: d.kind === 'text',
                isNumber: d.kind === 'number',
                checked: isOn(this.values[d.name]) ? 'CB_TRUE' : 'CB_FALSE',
                value: this.values[d.name]
            }));
    }

    helpOf(defs) {
        return defs.filter((d) => d.help).map((d) => ({ label: d.label, helpText: d.help }));
    }

    handleCheckboxChange(event) {
        this.send(event.target.name, event.detail.newValue, 'Boolean');
    }

    handleComboboxChange(event) {
        if (event.detail) {
            this.send(event.target.name, event.detail.newValue, event.detail.newValueDataType || 'String');
        }
    }

    handleNumberChange(event) {
        const raw = event.target.value;
        this.send(event.target.name, raw === '' ? null : String(raw), 'Integer');
    }

    send(name, newValue, dataType) {
        this.values = { ...this.values, [name]: newValue };
        const value = typeof newValue === 'boolean' ? newValue : newValue || null;
        this.dispatchEvent(
            new CustomEvent(CHANGE, {
                bubbles: true,
                cancelable: false,
                composed: true,
                detail: { name, newValue: value, newValueDataType: dataType }
            })
        );
    }
}
