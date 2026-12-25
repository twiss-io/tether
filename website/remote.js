// Local illustration only. The preview never opens a connection to a device.
(() => {
 const root=document.querySelector('#remote');
 const find=s=>root.querySelector(s);
 const slides=['Northbound','Field notes','The route'];

 const picture=`<div class="wall"><div class="menuline">●　Keynote　 File　 Edit <span>9:41</span></div>
 <div class="deck"><div class="titlebar"><i></i> Northbound.key</div>
 <div class="cover"><small>STUDIO REVIEW</small><strong></strong><small class="pagecount"></small></div></div>
 <div class="dockart"><i></i><i></i><i></i><i></i><i></i></div>
 <svg class="pointer" viewBox="0 0 22 26"><path fill="white" stroke="#111" stroke-width="1.3" d="M2 2L3 22L8 17L12 25L17 22L13 15L20 14Z"/></svg></div>`;
 find('.macview').innerHTML=picture;
 find('.mirror').innerHTML=picture;find('.mirror .wall').insertAdjacentHTML('beforeend','<span class="touchpoint"></span>');
 const track=find('.journey'), scene=find('.vista');
 const reduced=matchMedia('(prefers-reduced-motion: reduce)');
 const captions=[
  'Your iPhone mirrors the Mac. In View only, your desktop stays untouched.',
  'Pinch to zoom on your phone. The Mac keeps its original view.',
  'Switch to Controlling. Your finger now moves the Mac pointer.',
  'Tap the presentation on your phone. Both screens advance together.',
  'One more tap brings up the final slide. Close the viewer when you’re done.'
 ];
 const clamp=x=>Math.max(0,Math.min(1,x));
 function ease(a,b,p){const x=clamp((p-a)/(b-a));return x*x*(3-2*x)}
 let previous=-1, queued=false, outside=false;
 function draw(){
  queued=false;
  const rect=track.getBoundingClientRect();
  const offscreen=rect.top>innerHeight || rect.bottom<0;
  if(offscreen && outside)return;
  outside=offscreen;
  const distance=rect.height-scene.offsetHeight;
  const p=distance>1?clamp(-rect.top/distance):0;
  const chapter=[.075,.285,.52,.775].filter(t=>p>=t).length;
  const still=reduced.matches;
  const slide=Math.max(0,chapter-2);
  if(previous!==chapter){
   previous=chapter;
   const control=chapter>=2;
   root.dataset.mode=control?'control':'view';
   root.dataset.slide=slide;
   find('.session').textContent=control?'Controlling':'View only';
   find('.macstate').textContent=control?'Controlling':'Viewing';
   find('.magnify').textContent=chapter===1?'Fit':'Zoom';
   find('.caption').textContent='0'+(chapter+1)+' / 05';
   find('.advice').textContent=captions[chapter];
   root.querySelectorAll('.cover strong').forEach(el=>el.textContent=slides[slide]);
   root.querySelectorAll('.pagecount').forEach(el=>el.textContent='0'+(slide+1)+' / 03');
  }
  const zoom=ease(0,.15,p)-ease(.19,.31,p);
  const move=ease(.28,.51,p), last=ease(.56,.77,p);
  const tap=Math.min(Math.abs(p-.52),Math.abs(p-.775));
  const vars={
   '--progress':p,'--focus':still?0:Math.sin(p*Math.PI),
   '--approach':still?0:clamp(rect.top/Math.max(1,scene.offsetHeight)),
   '--pan':still?0:Math.sin(2*Math.PI*p),
   '--drift':still?0:p,'--zoom':1+.88*zoom,
   '--px':(26+47*move-12*last)+'%','--py':(45+18*move-24*last)+'%',
   '--touch':still?0:clamp(1-tap/.06),'--ring':.25+clamp(tap/.06)*1.8,
   '--lift':still?0:zoom,'--flash':still?0:clamp(1-tap/.035)
  };
  for(const [name,value] of Object.entries(vars))scene.style.setProperty(name,value);
 }
 function queue(){if(!queued){queued=true;requestAnimationFrame(draw)}}
 addEventListener('scroll',queue,{passive:true});
 addEventListener('resize',queue);
 addEventListener('pageshow',queue);
 reduced.addEventListener('change',queue);
 draw();
})();
