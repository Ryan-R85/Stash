import { LightningElement, api } from 'lwc';
import { FlowAttributeChangeEvent } from 'lightning/flowSupport';
import createSession from '@salesforce/apex/StashController.createSession';
import finalizeSession from '@salesforce/apex/StashController.finalizeSession';
import finalizeAndClose from '@salesforce/apex/StashController.finalizeAndClose';
import getState from '@salesforce/apex/StashController.getState';
import removeFile from '@salesforce/apex/StashController.removeFile';
import diagnose from '@salesforce/apex/StashController.diagnose';

const TYPES = {
    pdf: 'red',
    png: 'teal',
    jpg: 'teal',
    jpeg: 'teal',
    gif: 'teal',
    heic: 'teal',
    doc: 'blue',
    docx: 'blue',
    xls: 'green',
    xlsx: 'green',
    csv: 'green',
    ppt: 'amber',
    pptx: 'amber',
    zip: 'gray',
    txt: 'gray'
};

// The native uploader's own drop target is small. We stretch an invisible copy of it over our zone.
// These are the smallest sizes its drop target can have, used to work out the stretch.
const NATIVE_MIN_WIDTH = 140;
const NATIVE_MIN_HEIGHT = 24;
const MAX_LOG = 40;

// Turns whatever Salesforce threw into readable text: Apex body, Aura/LWR fields, or a plain Error.
function describeError(e) {
    if (!e) return 'Unknown error (nothing was returned).';
    const parts = [];
    const body = e.body;
    if (body) {
        if (typeof body === 'string') parts.push(body);
        else if (body.message) parts.push(body.message);
        if (Array.isArray(body)) body.forEach((b) => b && b.message && parts.push(b.message));
        if (body.pageErrors) body.pageErrors.forEach((p) => p.message && parts.push(p.message));
        if (body.fieldErrors) {
            Object.keys(body.fieldErrors).forEach((k) =>
                body.fieldErrors[k].forEach((f) => parts.push(`${k}: ${f.message}`))
            );
        }
        if (body.stackTrace) parts.push(body.stackTrace);
    }
    if (e.message && !parts.includes(e.message)) parts.push(e.message);
    if (e.status) parts.push(`HTTP ${e.status}${e.statusText ? ' ' + e.statusText : ''}`);
    if (!parts.length) {
        try {
            parts.push(JSON.stringify(e));
        } catch (err) {
            parts.push(String(e) + ' (' + String(err) + ')');
        }
    }
    return parts.join(' | ');
}

function formatSize(bytes) {
    if (bytes == null) return '';
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
    if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
    return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

export default class StashUploader extends LightningElement {
    @api label = 'Upload files';
    @api subtitle;
    /** Stash Profile (custom metadata) to use. Blank = this site's API name, then "Default". */
    @api profile;
    /** Auto-filled on record pages; an input in Flow. Files attach to this record if the profile allows it. */
    @api recordId;
    /** Optional cap for this placement. Can only LOWER the profile's limit. */
    @api maxFilesOverride;
    /** File types for this box only, like pdf,png. Can only narrow the profile's allowed types. */
    @api allowedExtensionsOverride;
    /** Set by Flow. Undefined when the component sits on a normal page instead of a Flow screen. */
    @api availableActions;
    /** Name of this box. Boxes with different names never show each other's earlier files. */
    @api boxId;
    /** Secret for the target record, when the profile requires a record key. */
    @api recordKey;
    /** Flow: files required before Next is allowed. 0 = optional. */
    @api minFiles = 0;
    /** Flow: when true, at least one file is required (or minFiles, if higher). */
    @api required = false;
    /** Flow: message shown when Next is blocked. Blank uses a default. */
    @api requiredMessage;
    /** Values for {var.Key} in the profile's file name template, as "Key=Value;Key2=Value2". */
    @api nameVariables;
    @api accentColor = '#0B5CAB';
    /** Extra CSS rules for this placement. Target the .cu-* classes or override the --cu-* variables. */
    @api customCss;
    /** Off by default. Turn on to see the debug panel (event log, Run diagnostics) and full error details. */
    @api showDebugPanel = false;
    /** Shows Salesforce's own upload button instead of the stretched drop area. */
    @api classicButton = false;

    // Flow outputs
    @api sessionToken;
    @api uploadedCount = 0;
    @api uploadedFileNames = [];
    @api uploadedDocumentIds = [];

    state;
    error;
    isLoading = true;
    isDragging = false;
    files = [];
    previousFiles = [];

    debugOpen = true;
    debugLog = [];
    checks = [];
    isDiagnosing = false;
    copyNote;
    notice;
    _noticeId = 0;
    _copyId = 0;
    _knownIds = new Set();
    _firstLoad = true;
    _logId = 0;

    _observer;
    _scope = 'cu-i-' + Math.random().toString(36).slice(2, 9);

    async connectedCallback() {
        this._instance = this._instance || Math.random().toString(36).slice(2, 7);
        try {
            // The page can move this component and connect it again. Keep working in the same session,
            // so files already uploaded stay listed and the flow keeps the same session token.
            if (this.state && this.state.token && new Date(this.state.expiresAt).getTime() > Date.now()) {
                try {
                    this.applyState(await getState({ token: this.state.token }));
                    this.setOutput('sessionToken', this.state.token);
                    this.log('info', 'Reconnected to the existing session');
                    return;
                } catch (e) {
                    this.log('info', 'Earlier session could not be reloaded. Starting a new one.', String(e));
                }
            }
            const override = Number.parseInt(this.maxFilesOverride, 10);
            this.log('info', `Component started (instance ${this._instance})`);

            this.log('info', 'Starting session', {
                profile: this.profile || '(auto)',
                recordId: this.recordId || '(none)',
                variables: this.nameVariables || '(none)'
            });
            const state = await createSession({
                request: {
                    profile: this.profile || null,
                    recordId: this.recordId || null,
                    maxFilesOverride: Number.isNaN(override) ? null : override,
                    variables: this.nameVariables || null,
                    extensionsOverride: this.allowedExtensionsOverride || null,
                    boxId: this.boxId || null,
                    recordKey: this.recordKey || null
                }
            });
            this.applyState(state);
            this.setOutput('sessionToken', state.token);
            this.log('ok', `Session ready. ${state.remaining} of ${state.maxFiles} files left.`);
        } catch (e) {
            this.fail('Could not start the session', e);
        } finally {
            this.isLoading = false;
        }
    }

    renderedCallback() {
        this.applyCustomCss();
        const zone = this.template.querySelector('.cu-zone');
        if (zone && !this._observer && typeof ResizeObserver !== 'undefined') {
            this._observer = new ResizeObserver(() => this.stretchNative());
            this._observer.observe(zone);
        }
        this.stretchNative();
    }

    disconnectedCallback() {
        if (this._observer) {
            this._observer.disconnect();
            this._observer = undefined;
        }
    }

    // Flow calls this when the user clicks Next / Finish.
    @api
    validate() {
        const min = this.effectiveMin;
        if (!this.state) {
            return { isValid: false, errorMessage: this.error || 'The uploader is still loading.' };
        }
        // Files saved on an earlier visit count too. If the flow re-creates this component after the files
        // were saved, the visitor has already met the requirement.
        if (this.files.length + this.previousFiles.length < min) {
            const msg = this.requiredMessage && String(this.requiredMessage).trim();
            this.showRequiredError = true;
            return {
                isValid: false,
                errorMessage: msg || `Upload at least ${min} file${min === 1 ? '' : 's'} to continue.`
            };
        }
        this.showRequiredError = false;
        // The files must be saved to the record before the flow moves on, and the visitor must be told if
        // that fails. Saving takes a moment, so the first click starts it and holds the screen. The next
        // click goes through once the save has worked.
        if (this.recordId && this.files.length && !this._saved) {
            const failedBefore = this._saveFailed;
            this.saveFilesToRecord();
            return {
                isValid: false,
                errorMessage: failedBefore
                    ? 'We could not save your files. Please click Next to try again. If it keeps failing, try again later.'
                    : 'Saving your files. Click Next again in a moment.'
            };
        }
        return { isValid: true };
    }

    _saved = false;
    _version = 0;
    isSubmitted = false;
    _saving = false;
    _saveFailed = false;

    async saveFilesToRecord() {
        if (this._saving || !this.recordId || !this.files.length) return;
        this._saving = true;
        this._saveFailed = false;
        const savingVersion = this._version;
        try {
            await finalizeSession({ token: this.state.token });
            if (savingVersion !== this._version) {
                // The file list changed while this save was running, so the new files still need saving.
                this._saving = false;
                this.saveFilesToRecord();
                return;
            }
            this._saved = true;
            this.error = undefined;
        } catch (e) {
            this._saveFailed = true;
            this.error = 'We could not save your files. Please click Next to try again. If it keeps failing, try again later.';
            this.log('error', 'Could not save the files to the record', describeError(e));
        } finally {
            this._saving = false;
        }
    }

    get effectiveMin() {
        const min = Number.parseInt(this.minFiles, 10) || 0;
        const isRequired = this.required === true || this.required === 'true';
        return isRequired ? Math.max(min, 1) : min;
    }

    get isRequired() {
        return this.effectiveMin > 0;
    }

    get requiredHint() {
        const min = this.effectiveMin;
        return `Required: upload at least ${min} file${min === 1 ? '' : 's'}.`;
    }

    get requiredErrorText() {
        const msg = this.requiredMessage && String(this.requiredMessage).trim();
        return msg || this.requiredHint;
    }

    get showRequiredHint() {
        return this.isRequired && this.files.length < this.effectiveMin && !this.showRequiredError;
    }

    // ---------------------------------------------------------------- view state

    isSubmitting = false;

    get isStandalone() {
        return this.availableActions === undefined;
    }

    get showSubmit() {
        return this.isStandalone && Boolean(this.recordId) && this.hasFiles && !this.isSubmitted;
    }

    get showHoldNote() {
        return !this.isStandalone && Boolean(this.recordId) && this.hasFiles;
    }

    async handleSubmit() {
        this.isSubmitting = true;
        try {
            const n = await finalizeAndClose({ token: this.state.token });
            this.isSubmitted = true;
            this.showNotice(n ? `${n} file${n === 1 ? '' : 's'} submitted` : 'Your files are submitted');
            this.dispatchEvent(new CustomEvent('submitted', { detail: { sessionToken: this.state.token } }));
        } catch (e) {
            this.fail('Could not submit the files', e);
        } finally {
            this.isSubmitting = false;
        }
    }

    get scopeClass() {
        return `cu-scope ${this._scope}`;
    }

    get themeStyle() {
        return `--cu-accent: ${this.accentColor || '#0B5CAB'};`;
    }

    get usedCount() {
        return this.state ? this.state.maxFiles - this.state.remaining : 0;
    }

    get ringStyle() {
        if (!this.state || !this.state.maxFiles) return '--cu-pct: 0deg';
        const pct = Math.min(1, this.usedCount / this.state.maxFiles);
        const warn = pct >= 1 ? ' --cu-ring: #d92d20;' : pct >= 0.8 ? ' --cu-ring: #dc6803;' : '';
        return `--cu-pct: ${Math.round(pct * 360)}deg;${warn}`;
    }

    get hasPrevious() {
        return this.previousFiles.length > 0;
    }

    get previousSummary() {
        const n = this.previousFiles.length;
        return `${n} file${n === 1 ? '' : 's'} from earlier visits. These do not count toward your limit.`;
    }

    get summaryText() {
        const total = this.files.reduce((sum, f) => sum + (f.sizeBytes || 0), 0);
        const n = this.files.length;
        return `${n} file${n === 1 ? '' : 's'} · ${formatSize(total)}`;
    }

    get isFull() {
        return this.isSubmitted || !this.state || this.state.remaining <= 0;
    }

    get hasFiles() {
        return this.files.length > 0;
    }

    get accept() {
        return (this.state?.allowedExtensions || []).map((ext) => `.${ext}`);
    }

    get chips() {
        const s = this.state;
        const chips = [];
        if (s.allowedExtensions.length) {
            chips.push(s.allowedExtensions.map((e) => e.toUpperCase()).join('  '));
        }
        chips.push(`Up to ${s.maxFileSizeMb} MB each`);
        chips.push(`${s.remaining} of ${s.maxFiles} left`);
        return chips;
    }

    get zoneClass() {
        let cls = 'cu-zone';
        if (this.isDragging && !this.isFull) cls += ' cu-zone-drag';
        if (this.isFull) cls += ' cu-zone-full';
        if (this.classicButton) cls += ' cu-zone-classic';
        return cls;
    }

    get nativeClass() {
        return this.classicButton ? 'cu-native cu-native-classic' : 'cu-native';
    }

    get zoneIcon() {
        return this.isFull ? 'utility:lock' : 'utility:upload';
    }

    get zoneTitle() {
        if (this.isSubmitted) return 'Files submitted';
        if (this.isFull) return 'Upload limit reached';
        if (this.isDragging) return 'Drop to upload';
        return 'Drag and drop files here';
    }

    get showBrowseHint() {
        return !this.isFull && !this.isDragging && !this.classicButton;
    }

    // ------------------------------------------------------------------- events

    // Highlights the zone while a file is dragged over it. The native uploader handles the drop itself.
    handleDrag(event) {
        const types = event.dataTransfer && event.dataTransfer.types;
        if (types && Array.from(types).indexOf('Files') === -1) return;
        this.isDragging = true;
    }

    // Clears the highlight when the drag leaves the zone (moving between things inside it does not count).
    handleDragLeave(event) {
        if (event.relatedTarget && event.currentTarget.contains(event.relatedTarget)) return;
        this.isDragging = false;
    }

    handleDrop() {
        this.isDragging = false;
    }

    handleUploadError(event) {
        this.fail('The upload component reported an error', event && event.detail ? event.detail : event);
    }

    async handleUploadFinished(event) {
        const names = ((event.detail && event.detail.files) || []).map((f) => f.name);
        this.log('ok', `Browser upload finished: ${names.join(', ') || '(no names)'}`);
        await this.refresh();
        if (this.files.length === 0) {
            this.log('error', 'Upload finished but this session has no files', 'Running checks to find out why.');
            if (this.showDebug) {
                this.debugOpen = true;
                await this.runDiagnostics();
            } else {
                this.error = 'Your file was sent but could not be confirmed. Please reload the page and try again.';
            }
            return;
        }
        const count = names.length || 1;
        this.showNotice(`${count} file${count === 1 ? '' : 's'} uploaded`);
        this.dispatchEvent(new CustomEvent('uploadfinished', { detail: { files: this.files } }));
        // Save to the record right away, so Next / Finish works on the first click.
        this.saveFilesToRecord();
    }

    async handleRemove(event) {
        if (this.isSubmitted) return;
        const documentId = event.currentTarget.dataset.id;
        try {
            await removeFile({ token: this.state.token, documentId });
            this.log('info', `Removed file ${documentId}`);
            await this.refresh();
            this.saveFilesToRecord();
        } catch (e) {
            this.fail('Could not remove the file', e);
        }
    }

    // ------------------------------------------------------------------ helpers

    async refresh() {
        try {
            this.applyState(await getState({ token: this.state.token }));
            this.error = undefined;
            this.log('info', `List refreshed: ${this.files.length} file(s), ${this.state.remaining} left`);
        } catch (e) {
            this.fail('Could not refresh the file list', e);
        }
    }

    // The server is the source of truth for the list, the names (after renaming) and the quota.
    applyState(state) {
        this.state = state;
        const known = this._knownIds;
        const firstLoad = this._firstLoad;
        this.files = (state.files || []).map((f) => {
            const color = TYPES[f.extension] || 'gray';
            const isNew = !firstLoad && !known.has(f.documentId);
            return {
                ...f,
                rowClass: isNew ? 'cu-file cu-file-new' : 'cu-file',
                badgeText: (f.extension || 'file').slice(0, 4).toUpperCase(),
                badgeClass: `cu-badge cu-badge-${color}`,
                sizeLabel: formatSize(f.sizeBytes)
            };
        });
        this.previousFiles = (state.previousFiles || []).map((f) => ({
            ...f,
            badgeText: (f.extension || 'file').slice(0, 4).toUpperCase(),
            badgeClass: `cu-badge cu-badge-${TYPES[f.extension] || 'gray'}`,
            sizeLabel: formatSize(f.sizeBytes)
        }));
        const nextIds = new Set(this.files.map((f) => f.documentId));
        if (nextIds.size !== known.size || [...nextIds].some((id) => !known.has(id))) {
            // Files were added or removed, so they need saving again.
            this._saved = false;
            this._version += 1;
        }
        this._firstLoad = false;
        this._knownIds = nextIds;
        this.setOutput('uploadedCount', this.files.length);
        this.setOutput('uploadedFileNames', this.files.map((f) => f.name));
        this.setOutput('uploadedDocumentIds', this.files.map((f) => f.documentId));
    }

    // Puts the admin's own CSS into the component. Everything here is data from the admin, never from a visitor.
    applyCustomCss() {
        const host = this.template.querySelector('.cu-custom-css');
        if (!host) return;
        const css = (this.customCss || '')
            .replace(/<\/?style[^>]*>/gi, '')
            .replace(/@import[^;]*;?/gi, '')
            // Nothing may load from, or call out to, another address, and no script-style hooks.
            .replace(/url\(\s*['"]?\s*(?!data:image\/)[^)]*\)/gi, 'none')
            .replace(/expression\s*\(|javascript:|-moz-binding|behavior\s*:/gi, '')
            .trim();
        if (host.dataset.applied === css) return;
        host.dataset.applied = css;
        while (host.firstChild) {
            host.removeChild(host.firstChild);
        }
        if (css) {
            const style = document.createElement('style');
            style.textContent = this.scopeCss(css);
            host.appendChild(style);
        }
    }

    // Style tags added by hand are not scoped to this component, so each rule is limited to this
    // uploader instance. Two uploaders on one screen can then each keep their own look.
    scopeCss(css) {
        const prefix = `.${this._scope} `;
        const scopeRules = (text) => {
            let out = '';
            let i = 0;
            while (i < text.length) {
                const open = text.indexOf('{', i);
                if (open === -1) break;
                const prelude = text.slice(i, open).trim();
                let depth = 1;
                let j = open + 1;
                while (j < text.length && depth > 0) {
                    if (text[j] === '{') depth++;
                    else if (text[j] === '}') depth--;
                    j++;
                }
                const body = text.slice(open + 1, j - 1);
                if (prelude.startsWith('@')) {
                    // @media, @supports and similar hold more rules. @keyframes and @font-face stay as they are.
                    const nested = /^@(media|supports|container|layer)\b/i.test(prelude);
                    out += `${prelude}{${nested ? scopeRules(body) : body}}`;
                } else if (prelude) {
                    const selectors = prelude
                        .split(',')
                        .map((s) => s.trim())
                        .filter(Boolean)
                        .map((s) => prefix + s.replace(/^(:root|html|body)\s*/i, ''))
                        .join(',');
                    out += `${selectors}{${body}}`;
                }
                i = j;
            }
            return out;
        }
        return scopeRules(css);
    }

    // Scales the invisible native uploader so its drop target covers the whole zone.
    stretchNative() {
        if (this.classicButton) return;
        const zone = this.template.querySelector('.cu-zone');
        const native = this.template.querySelector('.cu-native');
        if (!zone || !native) return;
        const sx = Math.max(1, zone.clientWidth / NATIVE_MIN_WIDTH);
        const sy = Math.max(1, zone.clientHeight / NATIVE_MIN_HEIGHT);
        native.style.transform = `translate(-50%, -50%) scale(${sx.toFixed(2)}, ${sy.toFixed(2)})`;
    }

    // Keeps the public property and (inside a Flow) the Flow variable in step.
    setOutput(name, value) {
        this[name] = value;
        this.dispatchEvent(new FlowAttributeChangeEvent(name, value));
    }

    showNotice(text) {
        // The notice fades out by itself (CSS). A new id makes the page draw it again so it fades again.
        this._noticeId += 1;
        this.notice = text;
    }

    get noticeItems() {
        return this.notice ? [{ key: `n${this._noticeId}`, text: this.notice }] : [];
    }

    get copyNotes() {
        return this.copyNote ? [{ key: `c${this._copyId}`, text: this.copyNote }] : [];
    }

    // Shows the real error on screen, logs it, and opens the debug panel.
    fail(what, e) {
        const text = describeError(e);
        // Visitors get the short, friendly message. The full detail only shows when the debug panel is on.
        const friendly = text.split(' [')[0];
        this.error = `${what}: ${this.showDebug ? text : friendly}`;
        this.log('error', what, text);
        this.debugOpen = true;
    }

    log(level, message, data) {
        let detail = '';
        if (data !== undefined) {
            detail = typeof data === 'string' ? data : JSON.stringify(data);
        }
        this._logId += 1;
        const entry = {
            id: this._logId,
            time: new Date().toLocaleTimeString(),
            level,
            message,
            detail,
            hasDetail: !!detail,
            rowClass: `cu-log cu-log-${level}`
        };
        if (this.showDebug) {
            console.log(`[Stash ${level}] ${message}`, detail);
        }
        this.debugLog = [entry, ...this.debugLog].slice(0, MAX_LOG);
    }

    // ------------------------------------------------------------------- debug panel

    get showDebug() {
        return this.showDebugPanel === true || this.showDebugPanel === 'true';
    }

    get debugToggleLabel() {
        return this.debugOpen ? 'Hide debug' : 'Debug';
    }

    get problemCount() {
        return this.debugLog.filter((l) => l.level === 'error').length + this.checks.filter((c) => !c.ok).length;
    }

    get hasProblems() {
        return this.problemCount > 0;
    }

    get diagnoseLabel() {
        return this.isDiagnosing ? 'Checking...' : 'Run diagnostics';
    }

    get hasChecks() {
        return this.checks.length > 0;
    }

    get hasLog() {
        return this.debugLog.length > 0;
    }

    toggleDebug() {
        this.debugOpen = true;
    }

    async runDiagnostics() {
        this.isDiagnosing = true;
        this.log('info', 'Running diagnostics');
        try {
            const result = await diagnose({
                token: (this.state && this.state.token) || this.sessionToken || null,
                profile: this.profile || null,
                recordId: this.recordId || null
            });
            this.checks = result.map((c, i) => ({
                ...c,
                key: `${i}-${c.name}`,
                icon: c.ok ? 'utility:success' : 'utility:error',
                variant: c.ok ? 'success' : 'error',
                rowClass: c.ok ? 'cu-check' : 'cu-check cu-check-bad'
            }));
            const bad = this.checks.filter((c) => !c.ok).length;
            this.log(bad ? 'error' : 'ok', bad ? `Diagnostics found ${bad} problem(s)` : 'Diagnostics: all checks passed');
        } catch (e) {
            this.fail('Diagnostics failed to run', e);
        } finally {
            this.isDiagnosing = false;
        }
    }

    async copyLog() {
        const lines = [
            ...this.checks.map((c) => `${c.ok ? 'OK ' : 'BAD'} ${c.name}: ${c.detail}`),
            ...[...this.debugLog].reverse().map((l) => `${l.time} [${l.level}] ${l.message} ${l.detail}`)
        ];
        const text = lines.join('\n');
        this._copyId += 1;
        try {
            await navigator.clipboard.writeText(text);
            this.copyNote = 'Copied';
        } catch (e) {
            this.log('info', 'Clipboard write was blocked', String(e));
            this.copyNote = 'Copy blocked here. Select the text and copy it by hand.';
        }
    }
}
