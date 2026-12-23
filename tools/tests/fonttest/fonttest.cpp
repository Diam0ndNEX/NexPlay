// NexPlay font test: which fonts, bold and italic faces the Windows engine can draw. Results: window + fonttest.log.
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <initguid.h>
#include <d2d1.h>
#include <dwrite.h>
#include <stdio.h>
#include <string>
#include <vector>
static FILE *lg;
static const wchar_t *TEXT_ = L"Low RAM Mode";
static const wchar_t *FAM[] = {L"Arial",L"Segoe UI",L"Tahoma",L"Verdana",L"Georgia",L"Times New Roman",L"Courier New",L"Consolas",L"Trebuchet MS",L"Calibri",L"Microsoft Sans Serif",L"MS Shell Dlg",L"MS Gothic",L"Meiryo",L"Helvetica",L"Impact",L"Comic Sans MS"};
struct Sink : IDWriteGeometrySink {
  int fig=0, pts=0; LONG rc=1;
  HRESULT WINAPI QueryInterface(REFIID, void **o) override { *o=this; return S_OK; }
  ULONG WINAPI AddRef() override { return ++rc; }
  ULONG WINAPI Release() override { return --rc; }
  void WINAPI SetFillMode(D2D1_FILL_MODE) override {}
  void WINAPI SetSegmentFlags(D2D1_PATH_SEGMENT) override {}
  void WINAPI BeginFigure(D2D1_POINT_2F, D2D1_FIGURE_BEGIN) override { fig++; }
  void WINAPI AddLines(const D2D1_POINT_2F*, UINT32 n) override { pts+=n; }
  void WINAPI AddBeziers(const D2D1_BEZIER_SEGMENT*, UINT32 n) override { pts+=n; }
  void WINAPI EndFigure(D2D1_FIGURE_END) override {}
  HRESULT WINAPI Close() override { return S_OK; }
};
static long gdi(const wchar_t *fam, int w, int it, wchar_t *face) {
  BITMAPINFO bi={}; bi.bmiHeader.biSize=sizeof(BITMAPINFOHEADER); bi.bmiHeader.biWidth=300; bi.bmiHeader.biHeight=-40; bi.bmiHeader.biPlanes=1; bi.bmiHeader.biBitCount=32;
  void *bits; HDC dc=CreateCompatibleDC(0); HBITMAP b=CreateDIBSection(dc,&bi,0,&bits,0,0); SelectObject(dc,b);
  HFONT f=CreateFontW(-22,0,0,0,w,it,0,0,DEFAULT_CHARSET,0,0,ANTIALIASED_QUALITY,0,fam); SelectObject(dc,f);
  GetTextFaceW(dc,64,face); SetBkMode(dc,TRANSPARENT); SetTextColor(dc,0xffffff); TextOutW(dc,2,2,TEXT_,lstrlenW(TEXT_)); GdiFlush();
  long s=0; for(int i=0;i<300*40;i++) s+=((unsigned char*)bits)[i*4+1]; DeleteDC(dc); DeleteObject(b); DeleteObject(f); return s/255;
}
static void run() {
  IDWriteFactory *F=0; HRESULT hr=DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),(IUnknown**)&F);
  fprintf(lg,"NexPlay font test 1; DWriteCreateFactory %08lx\n",(unsigned long)hr); if(!F) return;
  IDWriteFontCollection *C=0; F->GetSystemFontCollection(&C,FALSE);
  UINT32 n=C->GetFontFamilyCount(); fprintf(lg,"families %u:",n);
  for(UINT32 i=0;i<n;i++){ IDWriteFontFamily *f=0; C->GetFontFamily(i,&f); IDWriteLocalizedStrings *s=0; f->GetFamilyNames(&s); wchar_t b[128]=L""; s->GetString(0,b,128); char u[256]; WideCharToMultiByte(65001,0,b,-1,u,256,0,0); fprintf(lg," %s(%u);",u,f->GetFontCount()); s->Release(); f->Release(); }
  fprintf(lg,"\n");
  for(const wchar_t *fam: FAM) for(int v=0;v<4;v++) {
    int w=v&1?700:400, it=v>>1; wchar_t face[64]=L""; long g=gdi(fam,w,it,face);
    char line[600]; int k=sprintf(line,"%-20ls %s%s gdi=%ld face=%ls",fam,w==700?"bold ":"",it?"italic":"",g,face);
    UINT32 ix; BOOL ex=0; C->FindFamilyName(fam,&ix,&ex);
    if(!ex) sprintf(line+k," | dwrite: no family");
    else {
      IDWriteFontFamily *f=0; IDWriteFont *fo=0; IDWriteFontFace *ff=0; C->GetFontFamily(ix,&f); HRESULT h1=f->GetFirstMatchingFont((DWRITE_FONT_WEIGHT)w,DWRITE_FONT_STRETCH_NORMAL,it?DWRITE_FONT_STYLE_ITALIC:DWRITE_FONT_STYLE_NORMAL,&fo);
      HRESULT h2=fo?fo->CreateFontFace(&ff):h1;
      if(!ff) sprintf(line+k," | dwrite: match %08lx face %08lx",(unsigned long)h1,(unsigned long)h2);
      else {
        UINT32 cp[32]; UINT16 gi[32]; int len=lstrlenW(TEXT_); for(int i=0;i<len;i++) cp[i]=TEXT_[i]; ff->GetGlyphIndices(cp,len,gi); int miss=0; for(int i=0;i<len;i++) miss+=!gi[i];
        DWRITE_GLYPH_RUN r={}; r.fontFace=ff; r.fontEmSize=22; r.glyphCount=len; r.glyphIndices=gi;
        long cover=-1; HRESULT h3; IDWriteGlyphRunAnalysis *A=0; h3=F->CreateGlyphRunAnalysis(&r,1,0,DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC,DWRITE_MEASURING_MODE_NATURAL,2,30,&A);
        if(A){ RECT rc={}; A->GetAlphaTextureBounds(DWRITE_TEXTURE_CLEARTYPE_3x1,&rc); long W=rc.right-rc.left,H=rc.bottom-rc.top; cover=0; if(W>0&&H>0){ std::vector<BYTE> b(W*H*3); h3=A->CreateAlphaTexture(DWRITE_TEXTURE_CLEARTYPE_3x1,&rc,b.data(),b.size()); for(BYTE x:b) cover+=x; cover/=765; } A->Release(); }
        Sink s; HRESULT h4=ff->GetGlyphRunOutline(22,gi,0,0,len,FALSE,FALSE,&s);
        sprintf(line+k," | dwrite: sim=%d weight=%d style=%d type=%d missing=%d bitmap=%ld (%08lx) outline=%d figures %d points (%08lx)%s",(int)ff->GetSimulations(),(int)fo->GetWeight(),(int)fo->GetStyle(),(int)ff->GetType(),miss,cover,(unsigned long)h3,s.fig,s.pts,(unsigned long)h4,(cover<=0||!s.fig)?"  <<< BLANK":"");
        ff->Release();
      }
      if(fo) fo->Release(); f->Release();
    }
    fprintf(lg,"%s%s\n",line,g==0?"  <<< GDI BLANK":""); fflush(lg);
  }
  fprintf(lg,"done\n"); fflush(lg);
}
static LRESULT CALLBACK proc(HWND h,UINT m,WPARAM w,LPARAM l) {
  if(m==WM_PAINT){ PAINTSTRUCT p; HDC dc=BeginPaint(h,&p); SetBkMode(dc,TRANSPARENT); int y=8; for(const wchar_t *fam: FAM){ for(int v=0;v<4;v++){ HFONT f=CreateFontW(-22,0,0,0,v&1?700:400,v>>1,0,0,DEFAULT_CHARSET,0,0,5,0,fam); HGDIOBJ o=SelectObject(dc,f); TextOutW(dc,10+v*280,y,fam,lstrlenW(fam)); SelectObject(dc,o); DeleteObject(f);} y+=40; } EndPaint(h,&p); return 0; }
  if(m==WM_DESTROY){ PostQuitMessage(0); return 0; }
  return DefWindowProcW(h,m,w,l);
}
int WINAPI wWinMain(HINSTANCE i,HINSTANCE,PWSTR,int) {
  wchar_t p[MAX_PATH]; GetModuleFileNameW(0,p,MAX_PATH); std::wstring d(p); d=d.substr(0,d.rfind(L'\\')+1)+L"fonttest.log"; lg=_wfopen(d.c_str(),L"w"); if(!lg) return 1;
  WNDCLASSW c={}; c.lpfnWndProc=proc; c.hInstance=i; c.lpszClassName=L"NexFontTest"; c.hbrBackground=(HBRUSH)(COLOR_WINDOW+1); RegisterClassW(&c);
  HWND h=CreateWindowW(L"NexFontTest",L"NexPlay Font Test",WS_OVERLAPPEDWINDOW|WS_VISIBLE,0,0,1160,760,0,0,i,0); UpdateWindow(h); run();
  if(wcsstr(GetCommandLineW(),L"--exit")) return 0;
  MSG m; while(GetMessageW(&m,0,0,0)){ TranslateMessage(&m); DispatchMessageW(&m);} return 0;
}
