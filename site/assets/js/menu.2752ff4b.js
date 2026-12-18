// The mobile menu (below 768 px). Without JavaScript the button jumps to the footer's links.
document.addEventListener('DOMContentLoaded', function () {
  var button = document.querySelector('.nav-menu');
  var menu = document.getElementById('menu');
  if (!button || !menu) return;
  button.setAttribute('role', 'button');
  function set(open) {
    menu.classList.toggle('open', open);
    button.setAttribute('aria-expanded', open ? 'true' : 'false');
    button.setAttribute('aria-label', open ? 'Close menu' : 'Menu');
  }
  button.addEventListener('click', function (e) {
    e.preventDefault();
    set(!menu.classList.contains('open'));
  });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape' && menu.classList.contains('open')) { set(false); button.focus(); }
  });
  document.addEventListener('click', function (e) {
    if (menu.classList.contains('open') && !menu.contains(e.target) && !button.contains(e.target)) set(false);
  });
  window.matchMedia('(min-width: 768px)').addEventListener('change', function (m) { if (m.matches) set(false); });
});
