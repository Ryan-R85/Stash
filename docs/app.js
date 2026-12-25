const $ = (id) => document.getElementById(id);
const form = $('form');
const out = $('result');
const NAMES = { stash: 'Stash', lite: 'Stash Lite' };
const ID = /^04t[A-Za-z0-9]{12}(?:[A-Za-z0-9]{3})?$/;
const STEPS = {
    stash: ['Stash', [
        'In Setup, open Custom Metadata Types, then Stash Profile, Manage Records and Default. Set Allowed Objects, such as Case.',
        'Give people who upload the Stash Guest Access permission set.',
        'In Setup, open Apex Classes and choose Schedule Apex. Run StashSessionCleanup daily at 3 AM. It deletes files that never reached a record after 30 days.',
        'Add Stash Uploader to a record page, site page or flow screen.'
    ]],
    lite: ['Stash Lite', [
        'In Setup, open Custom Metadata Types, then Stash Lite Profile, Manage Records and Default. Set Allowed Objects.',
        'Give people who upload the Stash Lite Access permission set.',
        'Add Stash Lite Uploader to a record page, site page or flow screen.'
    ]],
    site: ['Only for Experience Cloud sites', [
        'In Setup, turn on Allow site guest users to upload files.',
        'Give the site’s guest user the permission set for your uploader.',
        'Publish the site, then test an upload in a private window.'
    ]]
};
const REMOVE = [
    ['stash', 'Take Stash Uploader off every record page, site page and flow. Delete old flow versions that use it.'],
    ['stash', 'In Setup, open Scheduled Jobs and delete the job that runs StashSessionCleanup.'],
    ['lite', 'Take Stash Lite Uploader off every record page, site page and flow. Delete old flow versions that use it.'],
    ['any', 'Remove its permission sets from everyone, including the site’s guest user.'],
    ['any', 'Export any upload records you must keep, such as for an audit.'],
    ['any', 'Open Installed Packages, choose Uninstall next to the package, and confirm. If Salesforce lists something still using it, remove that and try again.']
];
let data = null;

const ok = (v) => (v && ID.test(v.stash) && ID.test(v.lite) ? v : null);
function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text) e.textContent = text;
    return e;
}
function load() {
    try { return JSON.parse(localStorage.getItem('stash-steps')) || {}; } catch (e) { return {}; }
}
function save(done) {
    try { localStorage.setItem('stash-steps', JSON.stringify(done)); } catch (e) { /* progress is only a convenience */ }
}

function host() {
    const org = form.org.value;
    if (org !== 'domain') return org + '.salesforce.com';
    const h = $('domain').value.trim().toLowerCase().replace(/^https:\/\//, '').replace(/\/.*$/, '').replace(/\.lightning\.force\.com$/, '.my.salesforce.com');
    return /^[a-z0-9-]+(\.[a-z0-9-]+)*\.my\.salesforce\.com$/.test(h) ? h : null;
}

function drawRemove() {
    const h = host();
    const path = '/lightning/setup/ImportedPackage/home';
    $('removeLink').hidden = !h;
    $('removeHelp').textContent = h ? 'Opens the org you chose in step 2. If you land on another page, go to Setup and search for Installed Packages.' : 'Enter your My Domain address in step 2 first.';
    if (h) $('removeLink').href = form.org.value === 'domain' ? 'https://' + h + path : 'https://' + h + '/?startURL=' + encodeURIComponent(path);
    const both = form.stash.checked === form.lite.checked;
    const list = el('ol');
    REMOVE.filter(([k]) => k === 'any' || both || form[k].checked).forEach(([, text]) => list.append(el('li', '', text)));
    $('removeSteps').replaceChildren(list);
}

function buildSteps() {
    const done = load();
    Object.keys(STEPS).forEach((key) => {
        const box = el('div', 'list');
        box.id = 'steps-' + key;
        box.append(el('h3', '', STEPS[key][0]));
        STEPS[key][1].forEach((text, i) => {
            const row = el('label');
            const tick = el('input');
            tick.type = 'checkbox';
            tick.checked = done[key + i] === true;
            tick.addEventListener('change', () => { const d = load(); d[key + i] = tick.checked; save(d); });
            row.append(tick, el('span', '', text));
            box.append(row);
        });
        $('steps').append(box);
    });
}

function draw() {
    $('domainRow').hidden = form.org.value !== 'domain';
    $('steps-stash').hidden = !form.stash.checked;
    $('steps-lite').hidden = !form.lite.checked;
    drawRemove();
    if (!data) return;
    const v = ok(data.release);
    out.replaceChildren();
    if (!v) return out.append(el('p', 'note', 'No version has been published yet, so there is nothing to install today. Install buttons appear here with the first version.'));
    const picks = ['stash', 'lite'].filter((k) => form[k].checked);
    if (!picks.length) return out.append(el('p', 'mute', 'Choose Stash, Stash Lite or both in step 1.'));
    const h = host();
    if (!h) return out.append(el('p', 'mute', 'Enter your My Domain address in step 2. It ends in .my.salesforce.com.'));
    if (picks.includes('stash')) out.append(el('p', 'note', 'Stash blocks guest file uploads that don’t come through Stash or Stash Lite, across the whole org. Check your other guest upload forms first.'));
    const row = el('div', 'buttons');
    picks.forEach((k) => {
        const a = el('a', 'go', 'Install ' + NAMES[k] + ' ' + v.version);
        a.target = '_blank';
        a.rel = 'noopener';
        a.href = 'https://' + h + '/packaging/installPackage.apexp?p0=' + v[k];
        row.append(a);
    });
    out.append(row, el('p', 'mute',
        (picks.length > 1 ? 'Install one, wait for it to finish, then install the other. ' : '') +
        'Salesforce opens in a new tab. Log in, choose Install for Admins Only, then click Install.'));
}

buildSteps();
form.addEventListener('input', draw);
form.addEventListener('submit', (e) => e.preventDefault());
draw();
fetch('packages.json', { cache: 'no-store' })
    .then((r) => { if (!r.ok) throw new Error('not found'); return r.json(); })
    .then((j) => { data = j; draw(); })
    .catch(() => out.replaceChildren(el('p', 'note', 'The current version could not be loaded. Reload the page to try again.')));
