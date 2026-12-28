#include <assert.h>
#include "mesh_blink.h"

static void put16(char *p, uint16_t x) { memcpy(p,&x,2); }
static void put32(char *p, uint32_t x) { memcpy(p,&x,4); }
static void put64(char *p, uint64_t x) { memcpy(p,&x,8); }

static char *decode(HANDLE file, const char *bytes, DWORD n, unsigned channels)
{
    DWORD written=0;
    assert(SetFilePointer(file,0,NULL,FILE_BEGIN)==0);
    assert(WriteFile(file,bytes,n,&written,NULL) && written==n);
    return mesh_decode(mesh_format("MHRISE"),file,n,channels);
}

static bool fit_bytes(HANDLE f, char *m, DWORD size, float *gap, float *sculpt)
{
    DWORD written;
    assert(SetFilePointer(f,0,NULL,FILE_BEGIN)==0 && WriteFile(f,m,size,&written,NULL) && written==size);
    float weights[4]={0};
    LidFit eyes[2]={{.channel=0,.coeff=weights},{.channel=-1,.coeff=weights+2}};
    if (!lid_decode(mesh_format("RE4"),f,size,2,eyes,NULL)) return false;
    *gap=eyes[0].gap;
    *sculpt=weights[1];
    return true;
}

/* A single blink and sculpt share two material blocks, one for each lid.
 * Closed gap = 20 mm - 16 mm - 4 mm. The sculpt consumes 5 mm of travel. */
static void test_blink(HANDLE f)
{
    char m[2048]={0};
    memcpy(m,"MESH",4); put32(m+4,220822879); put32(m+8,sizeof m);
    put64(m+64,320); put64(m+72,192);
    put64(m+192,272); put64(m+200,768); put32(m+220,896); put32(m+236,384);
    put16(m+274,12); put32(m+284,384);
    put64(m+320,1); put64(m+352,368);
    put16(m+368,2); put64(m+384,432); put64(m+392,480);
    for (int j=0;j<2;j++) {
        char *t=m+432+16*j, *r=m+544+16*j;
        put16(t+2,2); put16(t+4,j); t[6]=1; put64(t+8,544+16*j);
        put32(r,16*j); put32(r+4,32*j); put32(r+8,16);
        float box[8]={-0.01f,-0.0511f,-0.01f,0,0.01f,0.0511f,0.01f,0};
        memcpy(m+480+32*j,box,32);
        for (int i=0;i<16;i++) {
            LidPoint p={0.0025f*i,j ? 0 : 0.02f,0};
            memcpy(m+768+(16*j+i)*12,&p,12);
            for (int c=0;c<2;c++) {
                int dy=(j ? 40 : -160)/(c ? 4 : 1);
                put32(m+1152+8*(32*j+16*c+i),1023u | ((511u+dy)<<11) | (1023u<<21));
            }
        }
    }
    float gap,sculpt;
    assert(fit_bytes(f,m,sizeof m,&gap,&sculpt));
    assert(fabsf(gap-1)<0.0001f && fabsf(sculpt+0.25f)<0.0001f);
    assert(!fit_bytes(f,m,1200,&gap,&sculpt));
    put32(m+220,894); assert(!fit_bytes(f,m,sizeof m,&gap,&sculpt)); put32(m+220,896);
    put64(m+440,UINT64_MAX); assert(!fit_bytes(f,m,sizeof m,&gap,&sculpt)); put64(m+440,544);
    put32(m+552,UINT32_MAX); assert(!fit_bytes(f,m,sizeof m,&gap,&sculpt)); put32(m+552,16);
    put16(m+372,1); assert(!fit_bytes(f,m,sizeof m,&gap,&sculpt)); put16(m+372,0);
    put16(m+368,1); assert(!fit_bytes(f,m,sizeof m,&gap,&sculpt));
    puts("PASS blink fit, split shapes, unsupported formats, sparse lids and malformed ranges");
}

/* The two Rise targets occupy different vertex spans. Their channel and
 * payload offsets are cumulative. The index buffer has its own address. */
static bool fit_rise(HANDLE f,char *m,DWORD size,bool *contact)
{
    DWORD written;
    assert(SetFilePointer(f,0,NULL,FILE_BEGIN)==0 && WriteFile(f,m,size,&written,NULL) && written==size);
    float weights[6]={0};
    LidFit eyes[2]={{.channel=0,.coeff=weights},{.channel=-1,.coeff=weights+3}};
    CtRequest req={.seed={2,-1,-1,-1,-1,-1}};
    bool ok=lid_decode(mesh_format("MHRISE"),f,size,3,eyes,&req);
    *contact=req.fit && req.fit->np>=5;
    ct_free(req.fit);
    if (!ok) return false;
    assert(eyes[0].count>=5 && fabsf(eyes[0].gap-1)<0.0001f);
    assert(fabsf(weights[1]+0.25f)<0.0001f && weights[2]==0);
    return true;
}

static void test_rise_fit(HANDLE f)
{
    char m[2624]={0};
    memcpy(m,"MESH",4); put32(m+4,21091000); put32(m+8,sizeof m);
    put64(m+24,128); put64(m+64,320); put64(m+72,560); put64(m+80,576);
    m[128]=1; put64(m+184,192); put64(m+192,208);
    put16(m+208,1); put64(m+216,224); put64(m+224,240); m[241]=1;
    put32(m+260,90); put32(m+268,32);
    put64(m+320,1); put64(m+352,368);
    put16(m+368,2); put64(m+384,432); put64(m+392,480);
    put32(m+436,32); put16(m+442,2); put16(m+444,255);
    put32(m+448,32); put32(m+452,32); put16(m+458,1);
    float box[8]={-0.01f,-0.0511f,-0.01f,0,0.01f,0.0511f,0.01f,0};
    memcpy(m+480,box,32); memcpy(m+512,box,32);
    put64(m+576,656); put64(m+584,768); put64(m+592,2368);
    put32(m+608,1536); put32(m+612,180); put32(m+628,768);
    put16(m+658,12); put32(m+668,768);
    for (int i=0;i<32;i++) {
        bool lower=i>=16;
        LidPoint v={0.0025f*(i%16),lower?0:0.02f,0};
        memcpy(m+768+12*i,&v,12);
        v.y=lower?0:0.0002f;
        memcpy(m+1152+12*i,&v,12);
        int step=lower?40:-160;
        int dy[3]={step,step/4,lower?-90:60};
        for (int c=0;c<3;c++)
            put32(m+1536+8*(c*32+i),1023u | ((511u+dy[c])<<11) | (1023u<<21));
    }
    for (int i=0;i<15;i++) {
        uint16_t tri[6]={i,i+16,i+1,i+1,i+16,i+17};
        memcpy(m+2368+12*i,tri,sizeof tri);
    }
    bool contact=false;
    assert(fit_rise(f,m,sizeof m,&contact) && contact);
    put64(m+592,UINT64_MAX);
    assert(fit_rise(f,m,sizeof m,&contact) && !contact);
    put64(m+592,2368); put16(m+2368,32);
    assert(fit_rise(f,m,sizeof m,&contact) && !contact);
    put16(m+2368,0); put32(m+448,33);
    assert(!fit_rise(f,m,sizeof m,&contact)); put32(m+448,32);
    put16(m+458,0); assert(!fit_rise(f,m,sizeof m,&contact)); put16(m+458,1);
    put16(m+442,3); assert(!fit_rise(f,m,sizeof m,&contact)); put16(m+442,2);
    put32(m+608,1535); assert(!fit_rise(f,m,sizeof m,&contact)); put32(m+608,1536);
    put64(m+80,UINT64_MAX); assert(!fit_rise(f,m,sizeof m,&contact));
    puts("PASS Rise blink, implicit ranges, separate face indices and invalid buffers");
}

static void test_contact(void)
{
    CtFit *f=calloc(1,sizeof *f);
    assert(f);
    f->nv=4;
    f->np=1;
    f->pairs[0]=(CtPair){0,1,0.02f};
    f->pose[0].y=0.01f;
    f->change[1].y=0.02f;
    assert(ct_limit(f,CT_LIP)==1);
    f->pose[0].y=-0.01f;
    assert(fabsf(ct_limit(f,CT_LIP)-0.5f)<0.00001f);
    f->change[1].y=-0.02f;
    assert(ct_limit(f,CT_LIP)==1);
    f->change[1].y=0.02f;
    f->pose[1].z=0.012f;
    assert(ct_limit(f,CT_LIP)==1);

    /* Front-facing skin triangle, with a single moving probe. */
    f->np=0;
    f->pose[0]=(LidPoint){0,0,0};
    f->pose[1]=(LidPoint){0.02f,0,0};
    f->pose[2]=(LidPoint){0,0.02f,0};
    f->pose[3]=(LidPoint){0.003f,0.003f,0.001f};
    f->change[1]=(LidPoint){0};
    f->change[3].z=0.002f;
    CtSurface *s=f->skin;
    s->count=s->nf=1;
    s->probes[0]=3;
    s->faces[0]=(CtFace){{0,1,2}};
    f->skin[1]=*s;
    assert(fabsf(ct_limit(f,CT_FRONT)-0.5f)<0.005f);
    assert(ct_limit(f,CT_RIGHT)==1);
    f->pose[3].x=0.04f;
    assert(ct_limit(f,CT_FRONT)==1); /* exposed through opening */
    f->pose[3].x=0.003f;
    f->change[3].z=0.0005f;
    assert(ct_limit(f,CT_FRONT)==1); /* pre-existing */
    f->pose[3].z=-0.001f;
    f->change[3].z=-0.002f;
    assert(fabsf(ct_limit(f,CT_LEFT)-0.5f)<0.005f);
    assert(ct_limit(f,CT_FRONT)==1);
    ct_free(f);
    puts("PASS lip order, tooth and brow depth, exposure, pre-existing contact");
}

int main(void)
{
    wchar_t path[1024], temp[MAX_PATH], name[MAX_PATH];
    const char *good="player/mod/f/pl279/f_arm279.mesh";
    assert(mesh_path(mesh_format("MHRISE"),good,strlen(good),path,1024));
    assert(wcsstr(path,L"natives\\STM\\player\\mod\\f\\pl279\\f_arm279.mesh.2109148288"));
    const char *bad[]={"player/mod/../a.mesh","player/mod/f/x.mesh:xx","player/mod/f//a.mesh","player/mod/f/.mesh","x:/outside.mesh"};
    for (size_t i=0;i<sizeof(bad)/sizeof(*bad);i++) assert(!mesh_path(mesh_format("MHRISE"),bad[i],strlen(bad[i]),path,1024));
    assert(GetTempPathW(MAX_PATH,temp) && GetTempFileNameW(temp,L"sks",0,name));
    HANDLE f=CreateFileW(name,GENERIC_WRITE|GENERIC_READ,0,NULL,CREATE_ALWAYS,FILE_FLAG_DELETE_ON_CLOSE,NULL);
    assert(f!=INVALID_HANDLE_VALUE);
    char b[256]={0};
    memcpy(b,"MESH",4); put32(b+4,21091000); put32(b+8,sizeof b); put16(b+18,3);
    put64(b+24,128); b[129]=1; put64(b+64,144); put64(b+112,160); put64(b+120,176);
    put16(b+160,2); put16(b+162,1);
    put64(b+176,208); put64(b+184,212); put64(b+192,220);
    memcpy(b+208,"mat\0Short\0",10); memcpy(b+220,"Node.Other",11);
    char *s=decode(f,b,sizeof b,2);
    assert(s && !strcmp(s,"Node.Other") && !strcmp(s+11,"Short"));
    free(s);
    assert(!decode(f,b,sizeof b,3));
    assert(!decode(f,b,108,2));
    put16(b+162,3); assert(!decode(f,b,sizeof b,2)); put16(b+162,1);
    put64(b+192,UINT64_MAX); assert(!decode(f,b,sizeof b,2)); put64(b+192,220);
    b[220]=(char)0xff; assert(!decode(f,b,sizeof b,2));
    memset(b+220,'a',sizeof b-220); assert(!decode(f,b,sizeof b,2));
    put64(b+112,UINT64_MAX); assert(!decode(f,b,sizeof b,2));
    const char *paths[]={"_mercenaries/character/ch/cha803.mesh",
                         "character/ch/ch0100.mesh","art/model/character/ch001.mesh"};
    for (unsigned i=0;i<3;i++) {
        const MeshFormat *fmt=mesh_format(i==0 ? "RE4" : i==1 ? "RE9" : "onimusha_wots");
        assert(fmt && mesh_path(fmt,paths[i],strlen(paths[i]),path,1024));
        assert(!mesh_path(fmt,good,strlen(good),path,1024));
        char m[320]={0};
        memcpy(m,"MESH",4); put32(m+4,i==0 ? 220822879 : i==1 ? 250904410 : 250203152);
        put32(m+8,sizeof m); put16(m+20,4);
        put64(m+(i ? 48 : 32),176); m[177]=1;
        put64(m+(i ? 120 : 104),184); put32(m+184,1);
        put64(m+(i ? 80 : 64),192); put64(m+(i ? 144 : 128),208);
        put64(m+(i ? 152 : 144),224);
        put16(m+208,3); put16(m+210,2);
        put64(m+240,256); put64(m+248,264);
        memcpy(m+256,"First",6); memcpy(m+264,"Second",7);
        DWORD written;
        assert(SetFilePointer(f,0,NULL,FILE_BEGIN)==0 && WriteFile(f,m,sizeof m,&written,NULL));
        s=mesh_decode(fmt,f,sizeof m,2);
        assert(s && !strcmp(s,"Second") && !strcmp(s+7,"First"));
        free(s);
        assert(!mesh_decode(fmt,f,sizeof m,1));
        assert(!mesh_decode(mesh_format(i==1 ? "ONIMUSHA_WOTS" : "RE9"),f,sizeof m,2));
    }
    assert(!mesh_format("UNKNOWN"));
    const char *wilds="art/model/character/ch03/ch03_0002.mesh";
    assert(mesh_path(mesh_format("MHWILDS"),wilds,strlen(wilds),path,1024));
    assert(wcsstr(path,L"ch03_0002.mesh.241111606"));
    test_blink(f);
    test_rise_fit(f);
    test_contact();
    CloseHandle(f);
    puts("PASS Rise, RE4, RE9 and Onimusha name remap, allowed paths, bad indices, truncation, invalid UTF-8 and malformed offsets");
    return 0;
}
