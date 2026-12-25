import * as THREE from './vendor/three.module.js';
function startOrbit(){
const canvas=document.querySelector('.sculpture canvas');
const options={alpha:true,antialias:true};
const context=canvas.getContext('webgl2',options);
if(!context) return;
const renderer=new THREE.WebGLRenderer({canvas,context,...options});
let failed=false;
renderer.debug.onShaderError=()=>{failed=true;canvas.hidden=true;canvas.previousElementSibling.hidden=false};
const scene=new THREE.Scene(),camera=new THREE.PerspectiveCamera(34,1,.1,20);
camera.position.z=5;
const group=new THREE.Group();
scene.add(group);
// The outline follows the two cubic segments from OrbitMark, revolved around Y.
const profile=[];
for(let i=0;i<=64;i++){
  const t=i/64,u=1-t;
  const r=.8*(.3*u*u*t+.99*u*t*t+t*t*t);
  const y=u*u*u+.93*u*u*t+.27*u*t*t;
  profile.push(new THREE.Vector2(r,-y));
}
profile.push(...profile.slice(0,-1).reverse().map(p=>new THREE.Vector2(p.x,-p.y)));
const metal=new THREE.ShaderMaterial({
 vertexShader:`varying vec3 n; varying vec3 eye;
 void main(){vec4 p=modelViewMatrix*vec4(position,1.);eye=-p.xyz;n=normalMatrix*normal;gl_Position=projectionMatrix*p;}`,
 fragmentShader:`varying vec3 n; varying vec3 eye;
 float band(float x,float center,float width){float v=(x-center)/width;return exp(-v*v);}
 void main(){
 vec3 N=normalize(n),V=normalize(eye),R=reflect(-V,N);
 float y=R.y+.28*R.x-.22*R.z;
 float rim=pow(1.-max(0.,dot(N,V)),3.);
 float light=.06+.28*(R.x*.5+.5)+.57*band(y,.48,.48)+.54*band(y,.65,.12);
 light*=.16+.84*smoothstep(-.15,.05,y);
 light+=.83*band(y,-.41,.045)+.51*band(y,-.64,.2)+.55*band(R.x,.83,.12);
 light+=.72*rim+.55*band(R.x,-.72,.05)*smoothstep(-.3,.8,R.y);
 gl_FragColor=vec4(vec3(.88,.93,1.)*light+vec3(.015,.02,.03),1.);
 }`
});
const star=new THREE.Mesh(new THREE.LatheGeometry(profile,80),metal);
star.scale.set(1,1,.46);
group.add(star);
const orbit=new THREE.Group();
group.add(orbit);
const ring=new THREE.Mesh(new THREE.TorusGeometry(1.05,.064,24,180),metal);
ring.scale.z=.7;
orbit.add(ring);
const moon=new THREE.Mesh(new THREE.SphereGeometry(.086,32,20),metal);
orbit.add(moon);
const motion=matchMedia('(prefers-reduced-motion: reduce)');
let tx=0,ty=0,x=0,y=0,frame,visible=true,last=0;
function draw(time=0){
 cancelAnimationFrame(frame);
 if(!visible||document.hidden||failed||context.isContextLost())return;
 const still=motion.matches,t=still?0:time*.001;
 if(!still) frame=requestAnimationFrame(draw);
 // Follow the display clock. Damping is time-based on both 60 Hz and ProMotion.
 const dt=last && time ? Math.min(100,time-last) : 16.67;
 last=time;
 const blend=1-Math.exp(-dt/108);
 x+=blend*(tx-x); y+=blend*(ty-y);
 const progress=Math.max(0,Math.min(1,scrollY/innerHeight));
 group.rotation.y=still?0:progress*3.6+x*.32+.13*Math.sin(t*.56);
 group.rotation.x=still?0:y*.18+.04*Math.sin(t*.8);
 group.position.y=.042*Math.sin(t*1.12);
 orbit.rotation.order='ZXY';
 orbit.rotation.z=.39+(still?0:progress*1.45)+.065*Math.sin(t*.75);
 orbit.rotation.x=1.29+.1*Math.sin(t*.6);
 moon.position.set(1.25*Math.cos(t*.53+.52),1.25*Math.sin(t*.53+.52),0);
 renderer.render(scene,camera);
 if(!canvas.previousElementSibling.hidden && !failed && !context.isContextLost() && renderer.info.render.calls>0 && canvas.width>0)canvas.previousElementSibling.hidden=true;
}
new ResizeObserver(()=>{
 renderer.setPixelRatio(Math.min(devicePixelRatio,1.65,1280/Math.max(1,canvas.clientWidth)));
 renderer.setSize(canvas.clientWidth,canvas.clientWidth,false);draw();
}).observe(canvas);
new IntersectionObserver(([e])=>{visible=e.isIntersecting;draw()}).observe(canvas);
addEventListener('pointermove',e=>{tx=e.clientX/innerWidth-.5;ty=e.clientY/innerHeight-.5},{passive:true});
motion.addEventListener('change',()=>draw());
document.addEventListener('visibilitychange',()=>draw());
canvas.addEventListener('webglcontextlost',()=>{canvas.previousElementSibling.hidden=false;visible=false;cancelAnimationFrame(frame)});
canvas.addEventListener('webglcontextrestored',()=>{visible=true;draw()});
}
try{startOrbit()}catch(error){console.warn('Using rendered Orbit artwork',error)}
