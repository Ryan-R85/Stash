// Fills in the install links from packages.json. One click here opens Salesforce's own install screen.
const ID = /^04t[A-Za-z0-9]{12}(?:[A-Za-z0-9]{3})?$/;
const PATH = '.salesforce.com/packaging/installPackage.apexp?p0=';

function say(text) {
    const box = document.getElementById('status');
    box.textContent = text;
    box.hidden = false;
}

fetch('packages.json', { cache: 'no-store' })
    .then((r) => { if (!r.ok) throw new Error('not found'); return r.json(); })
    .then(({ release }) => {
        if (!release || !ID.test(release.stash) || !ID.test(release.lite)) {
            say('Coming soon. The first version isn’t out yet.');
            return;
        }
        document.querySelectorAll('.actions').forEach((box) => {
            const id = release[box.dataset.key];
            box.querySelector('.go').href = 'https://login' + PATH + id;
            box.querySelector('.alt').href = 'https://test' + PATH + id;
            box.hidden = false;
        });
    })
    .catch(() => say('The install links didn’t load. Reload the page to try again.'));
