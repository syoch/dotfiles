# GLUT だけで 2D 文字列を画面相対配置する

## TL;DR
GLUT にはビットマップフォント（`glutBitmapCharacter` / `glutBitmapLength` / `glutBitmapHeight`）が標準で入っているので、FreeType もアトラスも不要。`gluOrtho2D(0, W, H, 0)` で「左上原点・y 下向き」の画面相対座標系を張り、アンカーで箱の位置を決め、行高 `glutBitmapHeight` を足して baseline を打つ。落とし穴は「色がラスタ位置でラッチされる」「`GL/glut.h` では `glutBitmapHeight` が宣言されない（`GL/freeglut.h` が要る）」「ラスタ位置が視錐台外だと後続が捨てられる」の 3 点。

## 最小核（検証済み）
```c
#include <GL/freeglut.h>          /* glutBitmapHeight は freeglut_ext.h 提供 */

static void ui_begin(int W, int H) {
    glMatrixMode(GL_PROJECTION); glLoadIdentity();
    gluOrtho2D(0, W, H, 0);       /* 左上原点・y 下向き */
    glMatrixMode(GL_MODELVIEW);  glLoadIdentity();
    glDisable(GL_DEPTH_TEST);
}
/* 箱(bw,bh)を余白 m でアンカー配置 → 箱の左上を返す */
static void anchor_xy(int W,int H,int bw,int bh,int m,int col,int row,int*ox,int*oy){
    *ox = m + col * ((W - 2*m - bw) / 2);   /* col: 0左 1中 2右 */
    *oy = m + row * ((H - 2*m - bh) / 2);   /* row: 0上 1中 2下 */
}
/* 1 行を箱左上(x,y)へ。y-down 系なので上端+行高 が baseline */
static void text_at_left_top(void *font, const char *s, int x, int y) {
    glColor3f(1,1,1);                                  /* ← ラスタ位置より前 */
    glRasterPos2i(x, y + glutBitmapHeight(font));
    for (const unsigned char *p=(const unsigned char*)s; *p; ++p)
        glutBitmapCharacter(font, *p);                  /* 送りは内部で進む */
}
```

## 実測で確定した前提（freeglut 3.8 / GLUT bitmap フォント）
- `glutBitmapHeight()` は `GL/glut.h` では宣言されない。`GL/freeglut.h`（`freeglut_ext.h`）で入る。
- `glRasterPos*` は「そのときの色」をラッチする。**色はラスタ位置より前に決める**。後の `glColor` は次の `glRasterPos` まで効かない（実測: 後から赤にしても白のまま）。
- モデルビュー変換はラスタ位置に効く。`glTranslated(dx,dy,0)` してから `glRasterPos2f(0,0)` でも配置できる（実測: translate(200,300)→インク x=[201,230] y=[300,313]）。
- ラスタ位置が視錐台外だと、その後の `glutBitmapCharacter` は無出力。次に有効な `glRasterPos` を打てば復帰する。
- y-up ortho でラスタ位置 y=Y を与えると、インクは `[Y+1, Y+30]`（ascii ディセンダは Y より下に出る）。y-down ortho では上下が反転し、Y は「上端から下向きの距離」ではなく「画面下端からの距離」になる（`glRasterPos` は常に GL の y-up で評価されるため）。`gluOrtho2D(0,W,H,0)` なら `rasterY = 上端 + 行高` が読みやすい。
- GLUT ビットマップフォントは固定サイズ・ドット行列。拡大するとドット感が出る（必要なら SDF か TrueType アトラスへ）。

## 落とし穴
- **y 軸の向き**を混ぜると「上下が反転した／1 行ずれる」になる。`glRasterPos` は常に GL の y-up で解釈されるので、y-down ortho で「上端+行高」を使うのが安全。
- 複数行: `y += glutBitmapHeight(font)` を繰り返すだけ。行間を広げたいなら `+ lineGap`。
- 中央/右寄せは `glutBitmapLength(font, s)` で行幅を測ってからアンカーで位置を決める（1 行ならこれで十分）。
- `glutBitmapLength` は ASCII 前提（unsigned char の列）。UTF-8 の日本語はビットマップフォントに無いので、CJK が要るなら FreeType + 動的グリフキャッシュか ImGui へ切り替える。
- 画面サイズは `glutGet(GLUT_WINDOW_WIDTH/HEIGHT)` を再取得して使う（生成時に要求したサイズと実際が違うことがある）。

## ビルド（NixOS）
- `nix-shell -p gcc freeglut libGLU xvfb --run '...'`、`gcc x.c -lGL -lGLU -lglut`
- ヘッドレス確認は `Xvfb :99 -screen 0 1024x768x24 & DISPLAY=:99 ./x`（`xvfb-run` が無い環境もある）、`LIBGL_ALWAYS_SOFTWARE=1`
