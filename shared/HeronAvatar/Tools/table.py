"""Writes CompanionCast.swift from the measured characters."""
import json,numpy as np,meas
C=dict(
 fox=dict(n='Fox',hat=(.885,.150,.100),col=.66,back=-.10,tuck=(.70,.25,.85),jy=-.031,mouth=.734,nose=.772,chin=.700,cw=.080,temple=.150,cz=0,coat='clay',out='night'),
 cat=dict(n='Cat',hat=(.880,.145,.095),col=.66,back=-.10,tuck=(.70,.25,.85),jy=-.031,mouth=.734,nose=.772,chin=.700,cw=.078,temple=.142,cz=0,coat='slate',out='rose'),
 owl=dict(n='Owl',hat=(.905,.200,.130),col=.575,back=-.20,tuck=(.70,.30,.85),jy=-.031,mouth=.690,nose=.722,chin=.632,cw=.120,temple=.270,cz=.01,coat='slate',out='reed'),
 frog=dict(n='Frog',hat=(.955,.165,.105),col=.675,back=-.17,tuck=(.90,.50,.90),jy=-.042,mouth=.783,nose=.835,chin=.700,cw=.170,temple=.200,cz=.02,coat='reed',out='sky'),
 dragon=dict(n='Dragon',hat=(.890,.150,.115),col=.61,back=-.17,tuck=(.70,.30,.85),jy=-.040,mouth=.689,nose=.745,chin=.650,cw=.110,temple=.215,cz=.04,coat='clay',out='night'),
 person=dict(n='Person',hat=(.880,.155,.120),col=.64,back=-.06,tuck=(.80,.12,.70),jy=-.01285,up=.757,lo=-.416,mouth=.690,nose=.745,chin=.660,cw=.085,temple=.160,cz=.04,coat='night',out='lagoon'),
 robot=dict(n='Robot',hat=(.945,.235,.150),col=.585,back=-.125,tuck=(1,.02,1),jy=-.012,up=.300,lo=-.260,mouth=.706,nose=.740,chin=.660,cw=.180,temple=.262,cz=.03,coat='sky',out='clay',lens=.048),
)
f3=lambda a:'%.4f'%(a+0.) if abs(a)>5e-5 else '0'
vec=lambda p:'['+', '.join(f3(x) for x in p)+']'
out=[]; rows={}
for k,c in C.items():
    P,J,W,js,piv,sub=meas.L(c['n']) if 0 else meas.L(c['n']); o=json.load(open(f"m_{c['n']}.json")); w=lambda *a:sum((W*(J==js.index(x))).sum(1) for x in a)
    skip=np.zeros(len(P),bool)
    for s in sub:
        if 'Brass' in s or s in('Lash',): skip[sub[s]]=1
    limb=w('armL','armR')>.35; q=P[~skip&~limb]
    def D(x,y,r=.012):
        for _ in range(6):
            m=(abs(q[:,0]-x)<r)&(abs(q[:,1]-y)<r)&(q[:,2]>-.02)
            if m.sum()>2: return float(np.percentile(q[m][:,2],92))
            r*=1.5
        return 0.
    sec=[r for r in o['sections']]
    hy,rx,rz=c['hat']
    S=[]
    for h,mid,r,fr,fs in sec:
        if h>hy+.03: continue
        cc=(fs-.845*fr)/.155; cc=min(max(cc,fr-1.15*r),fr-.45*r); S.append([h,cc,r,fr])
    S=np.array(S); S[:,1]=np.convolve(np.pad(S[:,1],1,'edge'),[.25,.5,.25],'valid')
    if k=='robot':
        S=np.array([[.20,.03,.10,.13],[.24,.03,.150,.150],[.33,.03,.182,.172],[.40,.03,.186,.190],[.47,.03,.184,.186],[.52,.03,.160,.160],[.56,.03,.09,.095],[.60,.03,.10,.10],[.64,.03,.215,.200],[.68,.03,.243,.219],[.72,.03,.252,.224],[.80,.03,.255,.225],[.88,.03,.245,.219],[.92,.03,.222,.204],[.955,.03,.150,.120]])
    top=[[hy+.03,S[-1][1],rx*.6,S[-1][1]+rz*.6],[hy+.075,S[-1][1],.025,S[-1][1]+.02]]; S=np.concatenate([S[S[:,0]<hy+.02],top])
    def front(x,y):
        i=next((i for i,r in enumerate(S) if r[0]>=y),len(S)-1); a,b=S[max(0,i-1)],S[i]; t=min(1,max(0,(y-a[0])/(b[0]-a[0]))) if b[0]>a[0] else 0; z=a+(b-a)*t; return z[1]+(z[3]-z[1])*max(0,1-(x/z[2])**2)**.5
    eL,eR=piv['eyeL'],piv['eyeR']; r=o['eyeR'] if k!='robot' else .040; lr=c.get('lens',max(1.25*r,.044)); hatz=(S[S[:,0]<=hy][-1][1])
    if k=='robot': lz=[(.236,.262)]*2
    else: lz=[(e[2]+r+.022,e[2]+r+.045) for e in(eL,eR)]
    cy=c['col']; ch=cy-.10; cr=np.interp(cy,S[:,0],S[:,2]),front(0,cy)-np.interp(cy,S[:,0],S[:,1])
    ny=c['nose']; nz=max(D(0,ny),front(0,ny)); s=.8 if k in('fox','cat','person') else 1
    mo=[(.004,-.021),(.024,-.024),(.049,-.041),(.068,-.041),(.080,-.024)]; my=c['mouth']+.024
    mus=[(x*s,my+(y+.021)*s) for x,y in mo]; mus=[(x,y,max(D(x,y,.008),front(x,y))+.002) for x,y in mus]
    cw,cn=c['cw'],c['chin']; chn=[(0,cn),(.4*cw,cn+.003),(.72*cw,cn+.026),(cw,cn+.062)]; chn=[(x,y,max(D(x,y,.010),front(x,y))) for x,y in chn]
    names=json.load(open(f"n_{c['n']}.json"))
    ex=', '.join(f'"{j}": {vec(piv[j])}' for j in('armL','armR','legL','legR'))
    tw=o['wide']; mx=o['max'][1]
    sole=lambda a:f'(center: [{f3((a[0]+a[1])/2)}, 0, {f3((a[2]+a[3])/2)}], size: [{f3(a[1]-a[0])}, {f3(a[3]-a[2])}])'
    hull=lambda a:'['+', '.join(f'[{f3(y)}, {f3(z)}]' for y,z in a)+']'
    b=names['base']; lum=', '.join(f'.{r.lower()}: {v}' for r,v in b.items()); nat={'coat':c['coat'],'outfit':c['out']}
    out.append(f'''    static let {k} = CompanionTraits(
        model: "{c['n']}",
        materials: {json.dumps(names['names'])},
        natural: [.coat: .{c['coat']}, .outfit: .{c['out']}{', .skin: .natural' if 0 else ''}],
        base: [{lum}],
        binding: CompanionBinding(
            head: {vec(piv['head'])}, brim: {vec(piv['brim'])}, jaw: {vec(piv['jaw'])},
            eyeL: {vec(eL)}, eyeR: {vec(eR)}, hat: {vec((0,hy,hatz))},
            collar: {vec((0,cy,front(0,cy)))}, chest: {vec((0,ch,front(0,ch)))},
            lensL: {vec((eL[0],eL[1],lz[0][1]))}, lensR: {vec((eR[0],eR[1],lz[1][1]))},
            upperPitch: {c.get('up',.755)}, lowerPitch: {c.get('lo',-.51)}, jawLocalY: {c['jy']},
            extra: [{ex}]
        ),
        fit: CompanionFit(
            lensRadius: {f3(lr)}, lensYaw: {0 if k=='robot' else .14}, lensPitch: {0 if k=='robot' else -.10}, temple: {c['temple']},
            lensL: {vec((eL[0],eL[1],lz[0][0]))}, lensR: {vec((eR[0],eR[1],lz[1][0]))},
            hatRadii: [{rx}, {rz}], collarRadii: [{f3(cr[0])}, {f3(cr[1])}],
            nose: {vec((0,ny,nz))},
            sections: [
                {(','+chr(10)+'                ').join(', '.join(f'({f3(a)}, {f3(b_)}, {f3(c_)}, {f3(d)})' for a,b_,c_,d in S[i:i+2]) for i in range(0,len(S),2))}
            ]
        ),
        centerZ: {c['cz']}, top: {f3(max(1,mx))}, width: {f3(tw)}, back: {c['back']},
        eyeRadius: {f3(r)}, tuck: [{c['tuck'][0]}, {c['tuck'][1]}, {c['tuck'][2]}],
        moustache: [{', '.join(vec(p) for p in mus)}],
        chin: [{', '.join(vec(p) for p in chn)}],
        soles: [{sole(o['soleL'])}, {sole(o['soleR'])}],
        hulls: [{hull(o['hullL'])},
                {hull(o['hullR'])}]
    )''')
open('cast.txt','w').write('\n\n'.join(out)); print('\n\n'.join(out[:1]+out[-1:]))
