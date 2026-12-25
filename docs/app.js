const box = document.getElementById('get');
const show = (id, on) => { document.getElementById(id).hidden = !on; };
let pick = null;

// Put the visitor's own system first. They can still choose the other one.
const agent = navigator.userAgent;
const phone = /Android|iPhone|iPad|Mobile/i.test(agent) || (/Mac/.test(agent) && navigator.maxTouchPoints > 1);
if (/Windows/.test(agent)) document.querySelector('.os').prepend(document.querySelector('[data-os=Windows]'));

document.querySelectorAll('[data-file]').forEach((button) => button.addEventListener('click', () => {
    pick = button.dataset;
    document.getElementById('get-title').textContent = 'Install ' + pick.name;
    show('ask', true);
    show('next', false);
    show('phone', phone);
    box.showModal();
}));
document.querySelectorAll('[data-os]').forEach((button) => button.addEventListener('click', () => {
    const os = button.dataset.os;
    const link = document.getElementById('again');
    link.href = 'download/' + pick.file + '-' + os + '.zip';
    link.click();
    show('steps-Mac', os === 'Mac');
    show('steps-Windows', os === 'Windows');
    show('ask', false);
    show('next', true);
}));
document.getElementById('close').addEventListener('click', () => box.close());
