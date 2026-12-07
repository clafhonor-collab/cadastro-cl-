// Proteção contra "clickjacking": o site não pode ser aberto escondido dentro de outro site.
// Roda antes de tudo (sem defer). Se a página estiver dentro de um iframe, esconde tudo e tenta
// abrir o site na janela principal. O GitHub Pages não permite o cabeçalho X-Frame-Options.
(function () {
  if (window.top === window.self) return;
  document.documentElement.style.display = 'none';
  try { window.top.location.replace(window.location.href); } catch (e) { /* bloqueado pelo outro site: a página continua escondida */ }
})();
