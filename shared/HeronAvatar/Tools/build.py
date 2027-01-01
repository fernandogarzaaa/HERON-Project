"""Gives a Practice Room partner arms, legs and separate coat and outfit surfaces, for the lake and the office."""
import os,sys,shutil,colorsys,json
from pxr import Usd,UsdGeom,UsdSkel,UsdShade,UsdUtils,Sdf,Gf,Vt
import numpy as np
from PIL import Image
from sec import load
S=lambda a,b,x: (lambda t:t*t*(3-2*t))(np.clip((x-a)/(b-a),0,1))
# arm: pivot |x|, height, inner and outer edge, where it fades towards the shoulder. leg: the same downwards.
C={
 'Vesper':dict(name='Fox',arm=(.125,.565,.100,.135,.50,.60),leg=(.060,.350,.27,.37),hip=.026),
 'Quill':dict(name='Owl',arm=(.265,.500,.225,.300,.42,.54),leg=(.092,.100,.06,.12)),
 'Basil':dict(name='Frog',arm=(.215,.545,.185,.245,.47,.58),leg=(.105,.185,.11,.21)),
 'Iris':dict(name='Person',arm=(.112,.560,.092,.128,.50,.60),leg=(.050,.330,.25,.35),hip=.026),
 'Ember':dict(name='Dragon',arm=(.190,.520,.170,.220,.44,.56),leg=(.110,.150,.09,.18)),
}
def role(n,h,s,v,c,jw):
    "0 stays as it is, 1 coat, 2 outfit, 3 skin"
    x,y,z=c.T; hd=h*360; r=np.zeros(len(h),int)
    if n=='Vesper':
        r[(hd>8)&(hd<34)&(s>.55)&(v>.42)&((z>.66)|(y>.13))]=1
        r[(hd>195)&(hd<250)&(s>.18)&(z<.68)&(z>.33)]=2
    if n=='Quill':
        r[(hd>185)&(hd<300)&(s>.025)&(z>.07)]=1
        r[(hd>38)&(hd<175)&(s>.13)&(v<.62)&(z<.60)&(z>.15)&(abs(x)<.31)]=2
    if n=='Basil':
        r[(hd>50)&(hd<130)&(s>.28)]=1
        r[(hd>165)&(hd<262)&(s>.03)&(v>.30)&(z<.68)&(z>.27)]=2
    if n=='Ember':
        r[((hd<16)|(hd>340))&(s>.40)&(v>.20)]=1
        r[(hd<16)&(z<.655)&(z>.545)&(abs(x)<.095)&(y<-.12)]=0
        r[(hd>185)&(hd<300)&(s>.04)&(z<.62)&(z>.24)&(abs(x)<.22)&~((y>.05)&(abs(x)>.16))]=2
    if n=='Iris':
        r[(hd>135)&(hd<212)&(s>.09)&(z<.68)&(z>.335)]=2
        r[(hd>8)&(hd<36)&(s>.42)&(v>.30)&((z<.90))&(z>.1)]=3
        r[(z>.62)&(r==0)&(v<.42)]=1
        r[(z>.885)&(r==3)]=1
    return r
def srgb(a): return np.where(a<=.04045,a/12.92,((a+.055)/1.055)**2.4)
def main(n,px=1536):
    cfg=C[n]; s,m,P,J,W,js=load(n); q='/Cast/Performance/%s/%s'%(n,n); P=P.astype(float)
    W=W.astype(float); info={}
    if n=='Vesper':   # the fox was drawn with its mouth open
        j=js.index('jaw'); P[:,2]+=.027*(W*(J==j)).sum(1)
    # weights
    e=W.shape[1]; body=np.where(J==0,W,0).sum(1); x,y,z=P.T
    px_,pz,x0,x1,z0,z1=cfg['arm']; low=(1-S(.40,.50,z))*cfg.get('hip',0); a=S(x0+low,x1+low*1.05,abs(x))*(1-S(z0,z1,z))
    if n=='Ember': a*=1-S(.04,.10,y)
    if n=='Vesper': a*=1-S(.10,.16,y)
    if n in('Quill',): a*=S(.12,.22,z)
    else: a*=S(cfg['leg'][1]*.35,cfg['leg'][1]*.35+.08,z)
    lx,lz,l0,l1=cfg['leg']; l=(1-S(l0,l1,z))*(1-a)
    if n in('Ember','Vesper'): l*=1-S(.075,.13,y)
    left=1-S(-.010,.010,x)
    L=len(js); names=js+['armL','armR','legL','legR']
    extra=np.stack([a*left,a*(1-left),l*left,l*(1-left)],1)*body[:,None]
    full=np.zeros((len(P),L+4)); np.add.at(full,(np.arange(len(P))[:,None].repeat(e,1),J),W)
    full[:,0]-=extra.sum(1); full[:,L:]=extra
    idx=np.argsort(-full,1)[:,:4]; w=np.take_along_axis(full,idx,1); w[w<1e-4]=0; idx[w==0]=0; w/=w.sum(1,keepdims=True)
    arm=a*body>.6; leg=l*body>.6
    ay=float(P[arm&(z>pz-.12),1].mean()); ly=float(P[leg&(z>lz-.08),1].mean()) if (leg&(z>lz-.08)).any() else 0
    piv={'armL':(-px_,ay,pz),'armR':(px_,ay,pz),'legL':(-lx,ly,lz),'legR':(lx,ly,lz)}
    # stage
    out=f'/tmp/uz/out/{cfg["name"]}'; shutil.rmtree(out,ignore_errors=True); os.makedirs(out+'/textures')
    s.GetRootLayer().Export(out+'/a.usdc'); s=Usd.Stage.Open(out+'/a.usdc'); m=UsdGeom.Mesh(s.GetPrimAtPath(q))
    m.GetPointsAttr().Set(Vt.Vec3fArray.FromNumpy(P.astype(np.float32)))
    b=UsdSkel.BindingAPI(m.GetPrim())
    b.CreateJointIndicesPrimvar(False,4).Set(Vt.IntArray.FromNumpy(idx.astype(np.int32).ravel()))
    b.CreateJointWeightsPrimvar(False,4).Set(Vt.FloatArray.FromNumpy(w.astype(np.float32).ravel()))
    k=UsdSkel.Skeleton(s.GetPrimAtPath('/Cast/Performance/Performance'))
    jt=list(k.GetJointsAttr().Get()); bt=list(k.GetBindTransformsAttr().Get()); rt=list(k.GetRestTransformsAttr().Get())
    if n=='Vesper':
        j=js.index('jaw'); g=Gf.Matrix4d(bt[j]); g[3,2]+=.027; bt[j]=g; g=Gf.Matrix4d(rt[j]); g[3,1]+=.027; rt[j]=g
    base=Gf.Vec3d(*bt[0].ExtractTranslation())   # every other body turns about the ground
    if base.GetLength()>1e-6:
        g=Gf.Matrix4d(bt[0]); g.SetTranslateOnly(Gf.Vec3d(0)); bt[0]=g; rt[0]=Gf.Matrix4d(g)
        for j,name in enumerate(js):
            if jt[j].count('/')==1: g=Gf.Matrix4d(rt[j]); g.SetTranslateOnly(g.ExtractTranslation()+Gf.Vec3d(base[0],base[2],-base[1])); rt[j]=g
    for name in names[L:]:
        X,Y,Z=piv[name]; jt.append('body/'+name); g=Gf.Matrix4d(bt[0]); g.SetRow(3,Gf.Vec4d(X,Y,Z,1)); bt.append(g)
        g=Gf.Matrix4d(1); g.SetRow(3,Gf.Vec4d(X,Z,-Y,1)); rt.append(g)
    k.GetJointsAttr().Set(jt); k.GetBindTransformsAttr().Set(bt); k.GetRestTransformsAttr().Set(rt)
    if k.GetJointNamesAttr().Get(): k.GetJointNamesAttr().Set([j.split('/')[-1] for j in jt])
    bl=k.GetPrim().GetAttribute('primvars:blender:bone_lengths')
    if bl and bl.Get(): bl.Set(Vt.FloatArray(list(bl.Get())+[.1]*4))
    # surfaces
    I=np.array(m.GetFaceVertexIndicesAttr().Get()); N=np.array(m.GetFaceVertexCountsAttr().Get()); off=np.concatenate([[0],np.cumsum(N)])
    st=UsdGeom.PrimvarsAPI(m).GetPrimvar('st'); uv=np.array(st.ComputeFlattened())
    if len(uv)==len(P): uv=uv[I]
    luma={}
    tex=f'/tmp/uz/tx/{n}/'
    for g in UsdGeom.Subset.GetAllGeomSubsets(m):
        F=np.array(g.GetIndicesAttr().Get()); mat=UsdShade.MaterialBindingAPI(g.GetPrim()).GetDirectBinding().GetMaterial()
        nm=g.GetPrim().GetName()
        if nm in('Lash','FaceChestnut','BurnishedBrass','WarmIvory','Warm_linen'): continue
        sh=[p for p in Usd.PrimRange(mat.GetPrim()) if p.IsA(UsdShade.Shader)]
        bs=[UsdShade.Shader(p) for p in sh if p.GetName()=='Principled_BSDF'][0]
        src=bs.GetInput('diffuseColor').GetConnectedSource()
        if not src: 
            print('  plain',nm,bs.GetInput('diffuseColor').Get()); continue
        fn=UsdShade.Shader(src[0]).GetInput('file').Get().path
        im=np.asarray(Image.open(tex+fn).convert('RGB')).astype(float)/255; H,Wd,_=im.shape
        sm=np.asarray(Image.open(tex+fn).convert('RGB').resize((Wd//4,H//4),Image.BOX)).astype(float)/255
        c=np.zeros((len(F),3)); cu=np.zeros((len(F),2))
        for t in range(3):
            c+=P[I[off[F]+t]]/3; cu+=uv[off[F]+t]/3
        cu%=1; col=im[np.clip(((1-cu[:,1])*H).astype(int),0,H-1),np.clip((cu[:,0]*Wd).astype(int),0,Wd-1)]
        mx=col.max(1); mn=col.min(1); d=np.maximum(mx-mn,1e-6)
        hh=np.where(mx==col[:,0],((col[:,1]-col[:,2])/d)%6,np.where(mx==col[:,1],(col[:,2]-col[:,0])/d+2,(col[:,0]-col[:,1])/d+4))/6
        r=role(n,hh,d/np.maximum(mx,1e-6),mx,c,None)
        # two rounds of voting among neighbours take away single stray faces
        vi=np.stack([I[off[F]+t] for t in range(3)],1)
        for _ in range(6):
            vote=np.zeros((len(P),4)); np.add.at(vote,(vi.ravel(),r.repeat(3)),1); r=vote[vi].sum(1).argmax(1)
        lin=srgb(col)@np.array([.2126,.7152,.0722])
        path=g.GetPrim().GetPath().GetParentPath()
        for k_,lab in ((1,'Coat'),(2,'Outfit'),(3,'Skin')):
            f=F[r==k_]
            if len(f)<40: 
                r[r==k_]=0; continue
            luma.setdefault(lab,[]).append((len(f),float(np.median(lin[r==k_]))))
            new=nm+lab; mp=mat.GetPath().GetParentPath().AppendChild(new); Sdf.CopySpec(s.GetRootLayer(),mat.GetPath(),s.GetRootLayer(),mp)
            for p in Usd.PrimRange(s.GetPrimAtPath(mp)):
                for at in p.GetAttributes():
                    cs=at.GetConnections()
                    if cs: at.SetConnections([c_.ReplacePrefix(mat.GetPath(),mp) for c_ in cs])
            ng=UsdGeom.Subset.Define(s,path.AppendChild(new)); ng.CreateElementTypeAttr('face'); ng.CreateFamilyNameAttr('materialBind'); ng.CreateIndicesAttr(Vt.IntArray.FromNumpy(np.sort(f).astype(np.int32)))
            UsdShade.MaterialBindingAPI.Apply(ng.GetPrim()).Bind(UsdShade.Material(s.GetPrimAtPath(mp)))
        g.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(np.sort(F[r==0]).astype(np.int32)))
    for p in s.Traverse():
        if p.IsA(UsdShade.Shader):
            i=UsdShade.Shader(p).GetInput('file')
            if i and i.Get():
                f=os.path.basename(i.Get().path); i.Set(Sdf.AssetPath('./textures/'+f))
                if not os.path.exists(out+'/textures/'+f):
                    im=Image.open(tex+'textures/'+f); im.thumbnail((px,px),Image.LANCZOS); im.save(out+'/textures/'+f,optimize=True)
    s.GetRootLayer().Export(out+'/b.usdc')
    z_=out+'.usdz'; os.path.exists(z_) and os.remove(z_)
    cw=os.getcwd(); os.chdir(out); UsdUtils.CreateNewUsdzPackage('b.usdc',z_); os.chdir(cw)
    info=dict(luma={k:sum(a*b for a,b in v)/sum(a for a,b in v) for k,v in luma.items()},piv=piv,subs=[(g.GetPrim().GetName(),len(g.GetIndicesAttr().Get())) for g in UsdGeom.Subset.GetAllGeomSubsets(m)])
    print(cfg['name'],os.path.getsize(z_)//1024,'KB',json.dumps(info))
if __name__=='__main__':
    for n in sys.argv[1:] or C: main(n)
