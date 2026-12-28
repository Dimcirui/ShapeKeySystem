/* Estimate closure from vertices which meet at the end of a blink. No renderer
 * pointers survive binding. All distances below are relative to the lid travel. */
#ifndef SKS_MESH_BLINK_H
#define SKS_MESH_BLINK_H
#include "mesh_names.h"
#include <math.h>

enum { LID_BINS=12, LID_MAX=4096 };
typedef struct { float x,y,z; } LidPoint;
typedef struct { LidPoint end; float dy; unsigned vertex; } LidMove;
typedef struct { unsigned upper,lower; float travel,score; } LidPair;
typedef struct {
    int channel;
    unsigned count;
    LidPair pairs[LID_BINS];
    float gap, *coeff;
} LidFit;

static int lid_order(const void *a, const void *b)
{
    float x=((const LidMove *)a)->end.x, y=((const LidMove *)b)->end.x;
    return (x>y)-(x<y);
}

/* Choose at most one pair per horizontal strip. This keeps a dense patch
 * of eyelashes or duplicate geometry from outweighing the rest of the lid. */
static bool lid_pairs(const LidPoint *pos, const LidPoint *delta, unsigned n, LidFit *fit)
{
    float peak=0;
    for (unsigned i=0;i<n;i++) if (-delta[i].y>peak) peak=-delta[i].y;
    if (peak<0.0001f || peak>0.25f) return false;
    LidMove *high=malloc(2*LID_MAX*sizeof(LidMove));
    if (!high) return false;
    LidMove *low=high+LID_MAX;
    unsigned nh=0,nl=0;
    bool ok=false;
    for (unsigned i=0;i<n;i++) {
        LidPoint d=delta[i], p=pos[i];
        if (d.y>=-0.48f*peak && d.y<=0.04f*peak) continue;
        if (nh>=LID_MAX || nl>=LID_MAX || !isfinite(p.x) || !isfinite(p.y) || !isfinite(p.z) ||
            fabsf(p.x)>1000 || fabsf(p.y)>1000 || fabsf(p.z)>1000) goto done;
        LidMove *v=d.y<0 ? &high[nh++] : &low[nl++];
        *v=(LidMove){{p.x+d.x,p.y+d.y,p.z+d.z},d.y,i};
    }
    if (nh<8 || nl<5 || (uint64_t)nh*nl>4000000) goto done;
    qsort(high,nh,sizeof(LidMove),lid_order);
    unsigned trim=(nh-1)/20, last=nh-1-trim;
    float fraction=(float)((nh-1)%20)/20;
    float x0=high[trim].end.x*(1-fraction)+high[trim+1].end.x*fraction;
    float width=high[last].end.x*(1-fraction)+high[last-1].end.x*fraction-x0;
    if (width<0.45f*peak || width>18*peak) goto done;
    LidPair best[LID_BINS]={0};
    for (unsigned i=0;i<nh;i++) {
        const LidMove *a=&high[i];
        float x=a->end.x-x0;
        if (x<0 || x>=width) continue;
        unsigned bin=(unsigned)(x*LID_BINS/width);
        if (bin>=LID_BINS) continue;
        for (unsigned j=0;j<nl;j++) {
            const LidMove *b=&low[j];
            float d=b->dy-a->dy;
            float dy=(a->end.y-b->end.y)/d-0.05f;
            if (fabsf(dy)>0.18f) continue;
            float dx=(a->end.x-b->end.x)/d, dz=(a->end.z-b->end.z)/d;
            float score=dx*dx+dz*dz+0.22f*dy*dy;
            if (score<0.16f*0.16f && (!best[bin].travel || score<best[bin].score))
                best[bin]=(LidPair){a->vertex,b->vertex,d,score};
        }
    }
    float energy=0, gap=0, left=width, right=0;
    for (unsigned i=0;i<LID_BINS;i++) {
        LidPair p=best[i];
        if (!p.travel) continue;
        float x=pos[p.upper].x+delta[p.upper].x-x0;
        if (x<left) left=x;
        if (x>right) right=x;
        energy+=p.travel*p.travel;
        gap+=p.travel*(pos[p.upper].y-pos[p.lower].y);
        fit->pairs[fit->count++]=p;
    }
    if (fit->count>=5 && right-left>width*0.36f && energy>0) {
        /* Least-squares gap / travel. Reuse the normalized projection for
         * every other shape, including shapes split across material groups. */
        fit->gap=gap/energy;
        for (unsigned i=0;i<fit->count;i++) fit->pairs[i].travel/=energy;
        ok=true;
    }
done:
    if (!ok) fit->count=0;
    free(high);
    return ok;
}

typedef struct {
    unsigned first,count,nruns,rows;
    uint64_t offset;
    const unsigned char *runs;
    uint32_t implicit_run[4];
    LidPoint scale;
} LidBlock;

static bool lid_span(uint64_t offset, uint64_t bytes, uint64_t limit)
{
    return offset<=limit && bytes<=limit-offset;
}

static LidPoint lid_unpack(uint32_t v, LidPoint scale)
{
    return (LidPoint){((int)(v&2047)-1023)*scale.x, ((int)((v>>11)&1023)-511)*scale.y,
                      ((int)(v>>21)-1023)*scale.z};
}

static int lid_row(const LidBlock *b, unsigned v)
{
    unsigned row=0;
    for (unsigned j=0;j<b->nruns;j++) {
        const unsigned char *r=b->runs+16*j;
        unsigned start=mesh_u32(r), count=mesh_u32(r+8);
        if (v>=start && v-start<count) return (int)(row+v-start);
        row+=count;
    }
    return -1;
}

#include "mesh_contact.h"

/* LOD0 with symmetric 11/10/11 deltas and normals. Only contact fitting
 * needs the index buffer. The blink-only path reads just the sampled spans. */
static bool lid_decode(const MeshFormat *fmt, HANDLE f, uint64_t size, unsigned n, LidFit eyes[2], CtRequest *contact)
{
    unsigned char h[176], mb[72], elements[16];
    if (!fmt || !n || n>8192 || size>UINT32_MAX ||
        !mesh_read(f,size,0,h,fmt->header_size) || memcmp(h,"MESH",4) ||
        mesh_u32(h+4)!=fmt->version || mesh_u32(h+8)!=size || mesh_u64(h+fmt->blend-8)) return false;
    bool rise=mesh_is_rise(fmt);
    /* Rise places a bone bounding-box table between the shapes and buffer. */
    uint64_t blend=mesh_u64(h+fmt->blend), buffer=mesh_u64(h+fmt->blend+(rise?16:8));
    if (blend<fmt->header_size || buffer<fmt->header_size) return false;
    if (!mesh_read(f,size,buffer,mb,sizeof mb) ||
        !mesh_read(f,size,mesh_u64(mb),elements,sizeof elements) ||
        mesh_u16(elements)!=0 || mesh_u16(elements+2)!=12 || mesh_u32(elements+4)) return false;
    uint64_t v=mesh_u64(mb+8);
    unsigned posbytes=mesh_u32(elements+12), nv=posbytes/12, bytes=mesh_u32(mb+(rise?32:28));
    /* Onimusha has two extra words before the packed vertex-data offset. */
    unsigned start=mesh_u32(mb+((rise || fmt->version==240704828) ? 52 : fmt->blend==64 ? 44 :
                               fmt->version==250203152 ? 68 : 60));
    if (v<fmt->header_size || v>8388608 || !nv || nv>300000 || posbytes%12 || start<posbytes || start>=bytes ||
        bytes-start>134217728 || !lid_span(v,bytes,size) || !lid_span(blend,40,v)) return false;

    bool ok=false;
    unsigned char *meta=malloc((size_t)v), *scratch=malloc(8*nv);
    LidPoint *pos=malloc(posbytes), *delta=calloc(nv,sizeof(LidPoint));
    LidBlock *blocks=NULL;
    if (!meta || !scratch || !pos || !delta || !mesh_read(f,size,0,meta,(DWORD)v) ||
        !mesh_read(f,size,v,pos,posbytes) || !mesh_u64(meta+blend)) goto done;
    uint64_t body=mesh_u64(meta+blend+32);
    if (!lid_span(body,32,v) || mesh_u16(meta+body+4)!=0) goto done;
    unsigned nb=mesh_u16(meta+body);
    uint64_t table=mesh_u64(meta+body+16), boxes=mesh_u64(meta+body+24);
    if (!nb || nb>1024 || !lid_span(table,16*nb,v) || !lid_span(boxes,32*nb,v)) goto done;
    blocks=calloc(nb,sizeof *blocks);
    if (!blocks) goto done;
    uint64_t next=0;
    unsigned channel=0;
    for (unsigned i=0;i<nb;i++) {
        const unsigned char *t=meta+table+i*16;
        LidBlock *b=blocks+i;
        unsigned box;
        if (rise) {
            /* One contiguous LOD0 span per target, with channels and deltas
             * stored in target order. The word at +12 is exporter residue. */
            b->first=channel;
            b->count=mesh_u16(t+10);
            channel+=b->count;
            if (mesh_u16(t+14) || channel>n) goto done;
            if (!b->count) continue;
            box=i;
            b->implicit_run[0]=mesh_u32(t);
            b->implicit_run[1]=(uint32_t)next;
            b->implicit_run[2]=mesh_u32(t+4);
            b->runs=(const unsigned char *)b->implicit_run;
            b->nruns=1;
        } else {
            b->first=mesh_u16(t); b->count=mesh_u16(t+2); b->nruns=t[6];
            box=mesh_u16(t+4);
            uint64_t runs=mesh_u64(t+8);
            if (!b->count || b->first+b->count>n || box>=nb || !b->nruns ||
                !lid_span(runs,b->nruns*16,v)) goto done;
            b->runs=meta+runs;
        }
        float a[8];
        memcpy(a,meta+boxes+box*32,32);
        for (int j=0;j<3;j++)
            if (!isfinite(a[j+4]) || a[j+4]<0 || a[j+4]>10 || a[j]!=-a[j+4]) goto done;
        b->scale=(LidPoint){a[4]/1023,a[5]/511,a[6]/1023};
        b->offset=v+start+next*8;
        for (unsigned j=0;j<b->nruns;j++) {
            const unsigned char *r=b->runs+j*16;
            unsigned count=mesh_u32(r+8);
            if (!count || count>nv-b->rows || mesh_u32(r)>nv-count ||
                mesh_u32(r+4)!=next+b->rows) goto done;
            b->rows+=count;
        }
        next+=(uint64_t)b->rows*b->count;
        if (next*8>bytes-start) goto done;
    }
    if (rise && channel!=n) goto done;
    if (contact && contact->seed[CT_JAW]>=0) {
        uint64_t indices=rise ? mesh_u64(mb+16) : v+bytes;
        unsigned total=mesh_u32(mb+24);
        unsigned length=rise ? mesh_u32(mb+36) : (total>bytes ? total-bytes : 0);
        if (indices>=v+bytes && length>=6 && lid_span(indices,length,size))
            contact->fit=ct_build(contact,fmt,f,size,meta,v,indices,length,
                                  pos,delta,nv,blocks,nb,scratch);
    }
    for (int e=0;e<2;e++) {
        LidFit *fit=eyes+e;
        if (fit->channel<0) continue;
        memset(delta,0,posbytes);
        for (unsigned i=0;i<nb;i++) {
            const LidBlock *b=blocks+i;
            unsigned index=(unsigned)fit->channel-b->first;
            if (index>=b->count) continue;
            if (!mesh_read(f,size,b->offset+index*b->rows*8,scratch,b->rows*8)) goto done;
            unsigned row=0;
            for (unsigned j=0;j<b->nruns;j++) {
                const unsigned char *r=b->runs+j*16;
                unsigned first=mesh_u32(r), count=mesh_u32(r+8);
                for (unsigned k=0;k<count;k++)
                    delta[first+k]=lid_unpack(mesh_u32(scratch+8*row++),b->scale);
            }
        }
        lid_pairs(pos,delta,nv,fit);
    }
    if (!eyes[0].count && !eyes[1].count) {
        ok=contact && contact->fit;
        goto done;
    }
    for (unsigned i=0;i<nb;i++) {
        const LidBlock *b=blocks+i;
        int row[2][LID_BINS][2], lo=(int)b->rows, hi=-1;
        for (int e=0;e<2;e++) for (unsigned j=0;j<eyes[e].count;j++) {
            const LidPair *p=&eyes[e].pairs[j];
            for (int k=0;k<2;k++) {
                int r=lid_row(b,k ? p->lower : p->upper);
                row[e][j][k]=r;
                if (r>=0 && r<lo) lo=r;
                if (r>hi) hi=r;
            }
        }
        if (hi<lo) continue;
        for (unsigned c=0;c<b->count;c++) {
            if (!mesh_read(f,size,b->offset+8*(c*b->rows+lo),scratch,(hi-lo)*8+4)) goto done;
            for (int e=0;e<2;e++) {
                float sum=0;
                for (unsigned j=0;j<eyes[e].count;j++) {
                    int *r=row[e][j];
                    int a=r[0]<0 ? 511 : (mesh_u32(scratch+8*(r[0]-lo))>>11)&1023;
                    int z=r[1]<0 ? 511 : (mesh_u32(scratch+8*(r[1]-lo))>>11)&1023;
                    sum+=(a-z)*eyes[e].pairs[j].travel;
                }
                eyes[e].coeff[b->first+c]+=sum*b->scale.y;
            }
        }
    }
    ok=true;
    for (int e=0;e<2;e++) {
        LidFit *p=eyes+e;
        if (p->count && fabsf(p->coeff[p->channel]+1)>0.01f) ok=false;
    }
done:
    free(blocks); free(meta); free(scratch); free(pos); free(delta);
    return ok;
}

/* A pending fit owns its file and copied channel names. The Lua closure and
 * worker each hold one reference. A scene change can drop the closure without
 * waiting for I/O, and the worker never touches Lua or a game object. */
typedef struct {
    LONG refs, ready;
    const MeshFormat *fmt;
    HANDLE file;
    DWORD size;
    int n;
    char keys[2][1024], *names;
    LidFit eyes[2];
    CtRequest contact;
    bool ok;
    float weights[];
} LidJob;

static void lid_release(LidJob *job)
{
    if (job && InterlockedDecrement(&job->refs)==0) {
        ct_free(job->contact.fit);
        free(job->names);
        free(job);
    }
}

static DWORD WINAPI lid_work(void *arg)
{
    LidJob *job=arg;
    char *name=job->names=mesh_decode(job->fmt,job->file,job->size,job->n);
    if (name) {
        CtRequest *r=&job->contact;
        for (int k=0;k<CT_SEEDS;k++) r->seed[k]=-1;
        for (int i=0;i<job->n;i++,name+=strlen(name)+1) {
            for (int e=0;e<2;e++) if (!strcmp(name,job->keys[e])) job->eyes[e].channel=i;
            if (!r->keys[0][0]) continue;
            for (int k=0;k<3;k++) if (!strcmp(name,r->keys[k])) r->seed[k]=i;
            const char *s=strrchr(name,'.');
            s=s?s+1:name;
            if (!_stricmp(s,"tooth_upper_back") || !_stricmp(s,"tooth_top_position_up")) r->seed[CT_TOP]=i;
            if (!_stricmp(s,"tooth_narrow")) r->seed[CT_TEETH]=i;
            if (!_stricmp(s,"tooth_lower_back") || !_stricmp(s,"tooth_under_position_down")) r->seed[CT_BOTTOM]=i;
        }
        if (job->eyes[0].channel>=0 || job->eyes[1].channel>=0 || r->seed[CT_JAW]>=0)
            job->ok=lid_decode(job->fmt,job->file,job->size,job->n,job->eyes,r);
    }
    CloseHandle(job->file);
    InterlockedExchange(&job->ready,1);
    lid_release(job);
    return 0;
}

static int l_lid_gc(lua_State *L)
{
    LidJob **slot=luaL_checkudata(L,1,"SKS.LidJob");
    lid_release(*slot);
    *slot=NULL;
    return 0;
}

/* nil while pending, an empty table when the mesh cannot be fitted. */
static int l_lid_poll(lua_State *L)
{
    LidJob **slot=luaL_checkudata(L,lua_upvalueindex(1),"SKS.LidJob");
    LidJob *job=*slot;
    if (!job) { lua_newtable(L); return 1; }
    if (!InterlockedCompareExchange(&job->ready,0,0)) return 0;
    int n=job->n;
    LidFit *eyes=job->eyes;
    lua_newtable(L);
    if (job->ok) {
        lua_createtable(L,(int)n,0);
        char *name=job->names;
        for (int i=1;i<=n;i++,name+=strlen(name)+1) {
            lua_pushstring(L,name);
            lua_rawseti(L,-2,i);
        }
        lua_setfield(L,-2,"names");
        ct_push(L,&job->contact);
        for (int e=0;e<2;e++) {
            LidFit *p=eyes+e;
            if (!p->count) continue;
            lua_newtable(L);
            lua_pushnumber(L,p->gap);
            lua_setfield(L,-2,"gap");
            lua_pushinteger(L,p->count);
            lua_setfield(L,-2,"samples");
            lua_newtable(L);
            for (int i=0;i<n;i++) if (i!=p->channel && fabsf(p->coeff[i])>=0.001f) {
                lua_pushnumber(L,p->coeff[i]);
                lua_rawseti(L,-2,i+1);
            }
            lua_setfield(L,-2,"coeff");
            lua_rawseti(L,-2,e+1);
        }
    }
    lid_release(job);
    *slot=NULL;
    return 1;
}

/* blink_fit(resource, count, blink1, blink2, previous_stamp, {jaw, browL, browR}).
 * Validate the renderer's complete channel set in Lua before using a fit. */
static int l_blink_fit(lua_State *L)
{
    const MeshFormat *fmt=active_mesh_format;
    size_t len=0;
    const char *s=luaL_checklstring(L,1,&len);
    lua_Integer n=luaL_checkinteger(L,2);
    const char *keys[2]={luaL_checkstring(L,3),luaL_checkstring(L,4)}, *old=lua_tostring(L,5);
    wchar_t path[1024];
    if (!fmt || n<1 || n>8192 || !mesh_path(fmt,s,len,path,1024) ||
        strlen(keys[0])>1023 || strlen(keys[1])>1023) return 0;
    char contact[3][1024]={{0}};
    if (lua_istable(L,6)) for (int k=0;k<3;k++) {
        lua_rawgeti(L,6,k+1);
        size_t bytes;
        const char *name=lua_tolstring(L,-1,&bytes);
        if (name && bytes<1024) memcpy(contact[k],name,bytes);
        lua_pop(L,1);
    }
    LidJob **slot=lua_newuserdatauv(L,sizeof(LidJob *),0);
    *slot=NULL;
    if (luaL_newmetatable(L,"SKS.LidJob")) {
        lua_pushcfunction(L,l_lid_gc);
        lua_setfield(L,-2,"__gc");
    }
    lua_setmetatable(L,-2);
    HANDLE f=CreateFileW(path,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,NULL,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,NULL);
    if (f==INVALID_HANDLE_VALUE) return 0;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(f,&info) || info.nFileSizeHigh) { CloseHandle(f); return 0; }
    char stamp[96];
    mesh_stamp(stamp,&info,(unsigned)n);
    if (old && !strcmp(old,stamp)) {
        CloseHandle(f);
        lua_pushboolean(L,0);
        lua_pushstring(L,stamp);
        return 2;
    }
    LidJob *job=calloc(1,sizeof *job+2*(size_t)n*sizeof(float));
    if (!job) { CloseHandle(f); return 0; }
    memcpy(job->contact.keys,contact,sizeof contact);
    job->refs=2;
    job->fmt=fmt;
    job->file=f;
    job->size=info.nFileSizeLow;
    job->n=(int)n;
    for (int e=0;e<2;e++) {
        memcpy(job->keys[e],keys[e],strlen(keys[e])+1);
        job->eyes[e].channel=-1;
        job->eyes[e].coeff=job->weights+e*n;
    }
    if (!QueueUserWorkItem(lid_work,job,WT_EXECUTEDEFAULT)) {
        CloseHandle(f);
        free(job);
        return 0;
    }
    *slot=job;
    lua_pushcclosure(L,l_lid_poll,1);
    lua_pushstring(L,stamp);
    return 2;
}
#endif
