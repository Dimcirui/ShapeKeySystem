#include <assert.h>
#include "rise_names.h"

static void put16(char *p, uint16_t x) { memcpy(p,&x,2); }
static void put32(char *p, uint32_t x) { memcpy(p,&x,4); }
static void put64(char *p, uint64_t x) { memcpy(p,&x,8); }

static char *decode(HANDLE file, const char *bytes, DWORD n, unsigned channels)
{
    DWORD written=0;
    assert(SetFilePointer(file,0,NULL,FILE_BEGIN)==0);
    assert(WriteFile(file,bytes,n,&written,NULL) && written==n);
    return rise_decode(file,n,channels);
}

int main(void)
{
    wchar_t path[1024], temp[MAX_PATH], name[MAX_PATH];
    const char *good="player/mod/f/pl279/f_arm279.mesh";
    assert(rise_path(good,strlen(good),path,1024));
    assert(wcsstr(path,L"natives\\STM\\player\\mod\\f\\pl279\\f_arm279.mesh.2109148288"));
    const char *bad[]={"player/mod/../a.mesh","player/mod/f/x.mesh:xx","player/mod/f//a.mesh","player/mod/f/.mesh","x:/outside.mesh"};
    for (size_t i=0;i<sizeof(bad)/sizeof(*bad);i++) assert(!rise_path(bad[i],strlen(bad[i]),path,1024));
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
    CloseHandle(f);
    puts("PASS Rise name remap, allowed paths, bad indices, truncation, invalid UTF-8 and malformed offsets");
    return 0;
}
