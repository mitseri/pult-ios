const b=document.getElementById('burger'),m=document.getElementById('menu');
function t(o){document.body.classList.toggle('menu-open',o)}
b.onclick=()=>t(!document.body.classList.contains('menu-open'));
m.onclick=e=>{if(e.target===m||e.target.closest('a'))t(false)};
addEventListener('keydown',e=>e.key==='Escape'&&t(false));
const here=location.pathname.split('/').pop()||'index.html';
m.querySelectorAll('a').forEach(a=>{if(a.getAttribute('href')===here||(here==='index.html'&&a.getAttribute('href')==='./'))a.classList.add('on')});
