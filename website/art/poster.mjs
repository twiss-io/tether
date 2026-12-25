// Render Orbit without a GPU using the same Three.js meshes, camera and studio lights.
// node art/poster.mjs | ffmpeg -f rawvideo -s 1600x1600 -pix_fmt rgba -i - -vf scale=960:960 -frames:v 1 -c:v libwebp -quality 94 chrome.webp
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const src=readFileSync('vendor/orbit-offline.js','utf8');
const header=src.slice(0,src.indexOf('function startOrbit()'));
const model=src.slice(src.indexOf('const scene=new THREE.Scene()'),src.indexOf('const motion=matchMedia'));
runInNewContext(header+model+'render(THREE,scene,camera,group,orbit,moon)})();',{console,render});
function render(T,scene,camera,group,orbit,moon){
 const width=1600;
 const buffer=new Uint8ClampedArray(width*width*4),depth=new Float32Array(width*width).fill(1);
 const band=(x,c,w)=>Math.exp(-(((x-c)/w)**2));
 const smooth=(a,b,x)=>{const t=Math.max(0,Math.min(1,(x-a)/(b-a)));return t*t*(3-2*t)};
 orbit.rotation.set(1.29,0,.39,'ZXY');
 moon.position.set(1.25*Math.cos(.52),1.25*Math.sin(.52),0);
 scene.updateMatrixWorld();camera.updateMatrixWorld();
 const N=new T.Vector3(),V=new T.Vector3(),R=new T.Vector3();
 scene.traverse(m=>{
  if(!m.isMesh)return;
  const norm=new T.Matrix3().getNormalMatrix(m.matrixWorld);
  const {position,normal}=m.geometry.attributes;
  const vertices=Array.from({length:position.count},(_,i)=>{
   const p=new T.Vector3().fromBufferAttribute(position,i).applyMatrix4(m.matrixWorld);
   const v=camera.position.clone().sub(p),n=new T.Vector3().fromBufferAttribute(normal,i).applyMatrix3(norm);
   p.project(camera);
   return {x:(1+p.x)*width/2,y:(1-p.y)*width/2,z:p.z,n,v};
  });
  const idx=m.geometry.index.array;
  for(let i=0;i<idx.length;i+=3){
   const a=vertices[idx[i]],b=vertices[idx[i+1]],c=vertices[idx[i+2]];
   const d=(b.y-c.y)*(a.x-c.x)+(c.x-b.x)*(a.y-c.y);
   if(d>=0)continue;
   const xmax=Math.max(a.x,b.x,c.x),ymax=Math.max(a.y,b.y,c.y);
   for(let j=Math.ceil(Math.min(a.y,b.y,c.y));j<=ymax;j++)
    for(let k=Math.ceil(Math.min(a.x,b.x,c.x));k<=xmax;k++){
     const u=((b.y-c.y)*(k-c.x)+(c.x-b.x)*(j-c.y))/d,w=((c.y-a.y)*(k-c.x)+(a.x-c.x)*(j-c.y))/d,q=1-u-w;
     if(Math.min(u,w,q)<0)continue;
     const index=j*width+k,z=a.z*u+b.z*w+c.z*q;
     if(depth[index]<=z)continue;
     depth[index]=z;
     N.copy(a.n).multiplyScalar(u).addScaledVector(b.n,w).addScaledVector(c.n,q).normalize();
     V.copy(a.v).multiplyScalar(u).addScaledVector(b.v,w).addScaledVector(c.v,q).normalize();
     R.copy(V).negate().reflect(N);
     const y=R.y+.28*R.x-.22*R.z,rim=(1-Math.max(0,N.dot(V)))**3;
     let l=.06+.28*(R.x*.5+.5)+.57*band(y,.48,.48)+.54*band(y,.65,.12);
     l*=.16+.84*smooth(-.15,.05,y);
     l+=.83*band(y,-.41,.045)+.51*band(y,-.64,.2)+.55*band(R.x,.83,.12);
     l+=.72*rim+.55*band(R.x,-.72,.05)*smooth(-.3,.8,R.y);
     buffer.set([255*(.88*l+.015),255*(.93*l+.02),255*(l+.03),255],index*4);
    }
  }
 });
 process.stdout.write(buffer);
}
