// One skippable sequence for the website and the demo phone.
function launchTether(host) {
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  const overlay=document.createElement('button');
  overlay.className='launch';
  overlay.setAttribute('aria-label','Skip Tether introduction');
  overlay.innerHTML=`<svg viewBox="-160 -160 320 320" aria-hidden="true">
    <circle class="shock" r="100"/>
    <ellipse class="arc" rx="115" ry="26" transform="rotate(-22)" pathLength="1"/>
    <path class="drawstar" pathLength="1" d="M0-130 C10-40 34-12 104 0 C34 12 10 40 0 130 C-10 40-34 12-104 0 C-34-12-10-40 0-130"/>
    <g transform="rotate(-22)">
      <path class="near cut" pathLength="1" d="M115 0 A115 26 0 0 1 -115 0"/>
      <path class="near" pathLength="1" d="M115 0 A115 26 0 0 1 -115 0"/>
    </g>
    <image x="-135" y="-135" width="270" height="270" href="orbit.svg"/>
  </svg><strong>Tether</strong>`;
  let timer;
  function finish(){
    clearTimeout(timer);
    overlay.remove();
    host.classList.remove('drawing');
    window.removeEventListener('keydown',finish);
    window.removeEventListener('wheel',finish);
    window.removeEventListener('touchmove',finish);
  }
  host.querySelector('.launch')?.click();
  host.classList.add('drawing');
  host.prepend(overlay);
  overlay.onclick=finish;
  window.addEventListener('keydown',finish);
  window.addEventListener('wheel',finish,{passive:true});
  window.addEventListener('touchmove',finish,{passive:true});
  setTimeout(()=>{if(overlay.isConnected)host.classList.remove("drawing")},1320);timer=setTimeout(finish,1940);
}
if(document.querySelector('.hero') && !location.hash && scrollY===0) launchTether(document.body);
