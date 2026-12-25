const $ = s => document.querySelector(s);
const all = s => [...document.querySelectorAll(s)];
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const story = $('#story'), hero = $('.hero'), privacy = $('.privacy');
const steps = all('.steps button');
let active = -1;
function chapter(index){
  if(index === active) return;
  active = index;
  story.dataset.step = index;
  $('#number').textContent = '0'+(index+1)+' / 03';
  all('article').forEach((a,i)=>a.hidden = i!==index);
  steps.forEach((button,i)=>button.setAttribute('aria-pressed',i===index));
}
chapter(0);
steps.forEach((button,i)=>button.onclick=()=>{
  if(getComputedStyle($('.sticky')).position === 'sticky'){
    const range = story.offsetHeight-$('.sticky').offsetHeight;
    window.scrollTo({top:story.offsetTop+range*[.07,.5,.93][i],behavior:'instant'});
  }
  chapter(i);
});
for(let i=0;i<32;i++){
  const bar=document.createElement('i');
  bar.style.height=(20+70*Math.sin(i*.31)**2)+'%';
  bar.style.animationDelay=-i*.12+'s';
  $('.wave').append(bar);
}
const demos=[
 ['A desk that sets itself up.','Ask for two apps side by side. Tether arranges your windows directly on the Mac, without sending the request to an AI model.','Put Safari on the left and Notes on the right.',['Safari','Research\nProject brief'],['Notes','Meeting notes\n+ Add a topic']],
 ['Keep the tests running.','Start a Claude Code or Codex job in a folder you’ve allowed. Follow progress from your phone and step in when a question comes up.','Run the tests and explain any failures.',['Codex  ·  Website','› Running tests…\n✓ Navigation passed\n✓ Search passed\n› Reviewing results']],
 ['One phrase, every morning.','Save a sequence of tasks as a routine. Start it with your voice or schedule it for a time when your Mac will be awake.','Start my morning routine.',['Morning routine','✓ Open Calendar\n✓ Open Notes\n✓ Set volume to 30%']]
];
function demo(index){
  const [title,description,command,...windows]=demos[index];
  const text=document.createElement('div');
  text.append(document.createElement('h3'),document.createElement('p'));
  $('.play').firstElementChild.replaceWith(text);
  $('.play h3').textContent=title;
  $('.play p').textContent=description;
  $('.command').textContent='“'+command+'”';
  $('.desktop').replaceChildren(...windows.map(([name,body])=>{
    const pane=document.createElement('div'), lines=document.createElement('small');
    lines.textContent=body; pane.append(name,lines); return pane;
  }));
  all('.tabs button').forEach((b,i)=>b.setAttribute('aria-pressed',i===index));
}
all('.tabs button').forEach((b,i)=>b.onclick=()=>demo(i));
demo(0);
const observer=new IntersectionObserver(entries=>entries.forEach(e=>{
  if(e.isIntersecting){e.target.classList.remove('waiting');observer.unobserve(e.target)}
}));
if(!reduced.matches) all('.reveal').forEach(el=>{el.classList.add('waiting');observer.observe(el)});
const sticky=$('.sticky'), sky=$('.sky'), sculpture=$('.sculpture'), transfer=$('.crossing');
const bound=n=>Math.max(0,Math.min(1,n));
let scheduled=false;
function scrollScene(){
  scheduled=false;
  const still=reduced.matches;
  const p=still?0:bound(scrollY/hero.offsetHeight);
  const range=story.offsetHeight-sticky.offsetHeight;
  const stage=range>0?bound((scrollY-story.offsetTop)/range):0;
  const privacyY=privacy.getBoundingClientRect().top;
  const journey=transfer.getBoundingClientRect();
  const travel=still?1:bound((innerHeight-journey.top-journey.height*.12)/(innerHeight*.58));
  if(range>0) chapter(Math.min(2,Math.floor(3*stage)));
  hero.style.setProperty('--travel',p);
  story.style.setProperty('--stage',still?0:stage);
  sky.style.transform=still?'':'translateY('+p*23+'%) scale('+(1+p*.13)+')';
  sculpture.style.transform=still?'':'translateY('+p*40+'%) scale('+(1+p*.61)+')';
  privacy.style.setProperty('--shift',still?'0%':Math.min(9,Math.max(-9,-privacyY/innerHeight*10))+'%');
  transfer.style.setProperty('--sent',travel*travel*(3-2*travel));
}
function scheduleScene(){if(!scheduled){scheduled=true;requestAnimationFrame(scrollScene)}}
addEventListener('scroll',scheduleScene,{passive:true});
addEventListener('resize',scheduleScene);
addEventListener('pageshow',scheduleScene);
reduced.onchange=()=>{scrollScene();all('.waiting').forEach(el=>el.classList.remove('waiting'))};
scrollScene();
