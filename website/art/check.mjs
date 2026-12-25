// Run with node art/check.mjs from website/. No desktop or network access required.
import assert from 'node:assert/strict';
import {readFileSync,existsSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const read = name=>readFileSync(name,'utf8');
for(const page of ['index.html','setup.html','phone.html']){
 const html=read(page);
 for(const [,url] of html.matchAll(/(?:href|src)="([^"]+)"/g)){
  if(url.startsWith('https://')||url==='./')continue;
  const [file,fragment]=url.replace(/\?.*$/,'').split('#');
  if(file) assert(existsSync(file),url);
  if(fragment) assert(read(file==='./'?'index.html':file||page).includes('id="'+fragment+'"'),url);
 }
}
for(const [,file] of read('site.css').matchAll(/url\(([^)]+)\)/g)) assert(existsSync(file),file);
const element=()=>({
 dataset:{},style:{setProperty(){}},classList:{add(){},remove(){}},children:[],
 append(...items){this.children.push(...items)},setAttribute(k,v){this[k]=v},
 replaceChildren(...items){this.children=items},getContext(){return null},
 firstElementChild:{replaceWith(){}},getBoundingClientRect(){return {top:0,height:500}}
});
const nodes={},one=s=>nodes[s]??=element(),many=s=>nodes[s]??=Array.from({length:3},element);
const events={};
const ctx={
 document:{documentElement:element(),querySelector:one,querySelectorAll:many,createElement:element},
 matchMedia:()=>({matches:false}),IntersectionObserver:class{observe(){} unobserve(){}},
 requestAnimationFrame:cb=>cb(),innerHeight:800,scrollY:0,addEventListener:(k,fn)=>events[k]=fn,
 getComputedStyle:()=>({position:'sticky'}),window:{scrollTo({top}){ctx.scrollY=top}}
};
Object.assign(one('#story'),{offsetHeight:2300,offsetTop:800});
one('.sticky').offsetHeight=one('.hero').offsetHeight=800;
runInNewContext(read('site.js'),ctx);
for(const i of [0,1,2,0]){
 ctx.scrollY=800+500*i;events.scroll();
 assert.equal(one('#story').dataset.step,i);
 assert.equal(many('article')[i].hidden,false);
 many('.tabs button')[i].onclick();
 assert.equal(one('.desktop').children.length,i===0?2:1);
 assert.equal(many('.tabs button')[i]['aria-pressed'],true);
}
many('.steps button')[2].onclick();events.scroll();
assert.equal(one('#story').dataset.step,2);
const bundle=read('vendor/orbit-offline.js');
const geometry=bundle.slice(0,bundle.indexOf('function startOrbit()'))+
 bundle.slice(bundle.indexOf('const scene=new THREE.Scene()'),bundle.indexOf('const motion=matchMedia'))+
 'for(const m of [star,ring,moon]){ m.geometry.computeBoundingSphere(); check(m.geometry.boundingSphere.radius>0); }})();';
runInNewContext(geometry,{check:assert,console});
console.log('Passed local links, asset references, chapter and feature controls, and all three mesh bounds.');

// Run the phone simulation in isolation. All example actions must work without
// device APIs, microphone, clipboard, storage or network access.
const phoneScript=read('phone.html').split('<script>')[1].split('</script>')[0];
const phoneEvents={},ui={};
const phoneNode=s=>ui[s]??={
 ...element(),querySelector(){return null},querySelectorAll(){return []},
 addEventListener(){},classList:{contains(){return false},toggle(){}}
};
const phoneContext={
 document:{querySelector:phoneNode,querySelectorAll:()=>[],addEventListener:(k,f)=>phoneEvents[k]=f},
 launchTether(){},matchMedia:()=>({matches:true})
};
runInNewContext(phoneScript,phoneContext);
const tap=go=>phoneEvents.click({target:{closest:()=>({
 dataset:{go},querySelector:()=>phoneNode('.switch'),setAttribute(){}
})}});
for(const name of ['Home','Screen','Files','Agents','Automations']){
 assert.match(ui['.previewTabs'].innerHTML,new RegExp('data-go="'+name+'"'));
 tap(name);
 assert.ok(ui.section.innerHTML.length>60);
}
tap('toggleRule');assert.match(ui['.notice'].textContent,/paused/);
tap('addRule');assert.match(ui.section.innerHTML,/Mac wakes/);
tap('Files');tap('export');assert.match(ui.section.innerHTML,/Saved/);
tap('copyDown');assert.match(ui['.notice'].textContent,/to iPhone/);
tap('Agents');tap('job');assert.match(ui.section.innerHTML,/24 checks passed/);
tap('Home');tap('speak');tap('Settings');assert.match(ui.section.innerHTML,/switch on/);
console.log('Passed phone tabs, sample transfers, alerts, agent result and voice setting.');

// Drive the same progressive screen scene in both directions.
let progress=0;
const sceneNodes={},lookup=s=>sceneNodes[s]??={...element(),insertAdjacentHTML(){}};
const remote={...element(),querySelector:lookup,querySelectorAll:()=>[]};
lookup('.journey').getBoundingClientRect=()=>({top:-1600*progress,bottom:2400-1600*progress,height:2400});
lookup('.vista').offsetHeight=800;
let scroll;
runInNewContext(read('remote.js'),{
 document:{querySelector:()=>remote},innerHeight:800,
 matchMedia:()=>({matches:false,addEventListener(){}}),
 requestAnimationFrame:fn=>fn(),addEventListener:(key,fn)=>{if(key==='scroll')scroll=fn}
});
for(const [p,index,mode] of [[0,0,'view'],[.18,0,'view'],[.4,0,'control'],[.65,1,'control'],[1,2,'control'],[0,0,'view']]){
 progress=p;scroll();
 assert.equal(remote.dataset.mode,mode);
 assert.equal(remote.dataset.slide,index);
}
console.log('Passed live viewer scroll, pointer control, slide advancement and rewind.');
