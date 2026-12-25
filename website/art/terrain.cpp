// Offline landscape renderer. Pipe the PPM into ffmpeg to encode the WebP.
#include <cmath>
#include <cstdio>
#include <algorithm>
#include <random>
using namespace std;
const int W=2560,H=1600;
double pixels[H][W],tex[512][512];
mt19937 rng(71);
double random01(){return double(rng())/rng.max();}
double smooth(double x){return x*x*(3-2*x);}
double noise(double x,double y){
 int a=floor(x),b=floor(y);double u=smooth(x-a),v=smooth(y-b);
 auto row=[&](int i){return tex[i&511][a&511]*(1-u)+tex[i&511][(a+1)&511]*u;};
 return row(b)*(1-v)+row(b+1)*v;
}
double ridge(double x,double y){
 double v=0,w=1;
 for(int j=0;j<10;j++){
  v+=w*(.4-abs(noise(x,y)));
  double z=x*1.84+y*.92;y=y*1.84-x*.92;x=z;w*=.515;
 }
 return v;
}
int main(){
 for(auto &row:tex)for(auto &t:row)t=random01()*2-1;
 for(int i=0;i<W;i++){
  double x=i/double(W),glow=exp(-pow((x-.73)*3.6,2));
  for(int j=0;j<H;j++){
   double y=j/double(H);
   double haze=exp(-pow((y-.81)*3,2))*(.052+.7*glow);
   pixels[j][i]=.025+haze*(.96+.06*ridge(6*x,4*y))+.1*glow*y;
  }
  for(int layer=0;layer<5;layer++){
   double elevation=.82+.057*layer-abs(x-.62)*(.18+.035*layer)-.075*cos(5*x+layer*1.2);
   double top=elevation-.128*ridge(6*x+layer*27,layer*11);
   for(int k=0;k<430;k++){
    double z=k/430.;
    double u=6*x+layer*27+z*.4, v=layer*11+z*.85;
    double h=elevation+.37*z-.128*ridge(u,v);
    if(h>top){
     double slope=(ridge(u+.003,v)-ridge(u-.003,v))/.006;
     double brightness=pow(max(0.,.44+slope*(x<.65?1:-1)*.045),1.6);
     double fog=pow(.49,layer)*(.08+.45*glow);
     for(int j=max(0,int(top*H));j<min(H,int(h*H));j++)
      pixels[j][i]=.016+fog+(.04+.22*glow)*brightness*exp(-4*z);
     }
    top=h;
   }
  }
 }
 for(int s=0;s<1300;s++){
  int i=3+random01()*(W-7),j=3+random01()*(H*.63);
  double l=.56*pow(random01(),3);
  if(pixels[j][i]>.32)continue;
  for(int x=-2;x<=2;x++)for(int y=-2;y<=2;y++)pixels[j+y][i+x]+=l*exp(-(x*x+y*y)/(.48+l));
 }
 printf("P6\n%d %d\n255\n",W,H);
 for(auto &row:pixels)for(double p:row){
  double g=(random01()-.5)*.026;
  for(double c:{.83,.94,1.12})putchar(clamp(int((p*c+g)*255),0,255));
 }
}
