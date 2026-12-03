using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using static Rudolph.Native;

namespace Rudolph;

// 좌표계 메모
//  - 펫 위치/속도/화면 영역은 "논리 단위"(= 물리 픽셀 / 배율) + Windows 방향(y가 아래로 증가)으로 계산한다.
//  - 파티클은 맥 버전과 똑같이 창 안에서 y가 위로 증가하는 좌표로 저장하고, 그릴 때만 뒤집는다.

struct Particle
{
    public string[] Sprite;
    public float X, Y, VX, VY;   // 창 안 좌표 (y 위쪽이 +)
    public float Age, Life, Scale;
    public Color Color;
}

/// 32bit 프리멀티플라이드 비트맵 + UpdateLayeredWindow
sealed class LayeredSurface : IDisposable
{
    public readonly int Size;
    public readonly Bitmap Bitmap;
    readonly IntPtr memDC, hBmp, oldBmp;

    public LayeredSurface(int size)
    {
        Size = size;
        var bi = new BITMAPINFOHEADER
        {
            biSize = (uint)Marshal.SizeOf<BITMAPINFOHEADER>(),
            biWidth = size, biHeight = -size,   // 음수 = 위에서 아래로
            biPlanes = 1, biBitCount = 32,
        };
        IntPtr screen = GetDC(IntPtr.Zero);
        memDC = CreateCompatibleDC(screen);
        ReleaseDC(IntPtr.Zero, screen);
        hBmp = CreateDIBSection(memDC, ref bi, DIB_RGB_COLORS, out IntPtr bits, IntPtr.Zero, 0);
        oldBmp = SelectObject(memDC, hBmp);
        Bitmap = new Bitmap(size, size, size * 4, PixelFormat.Format32bppPArgb, bits);
    }

    public void Present(IntPtr hwnd, int x, int y, byte alpha)
    {
        var dst = new POINT(x, y);
        var src = new POINT(0, 0);
        var sz = new SIZE(Size, Size);
        var blend = new BLENDFUNCTION
        {
            BlendOp = AC_SRC_OVER, BlendFlags = 0, SourceConstantAlpha = alpha, AlphaFormat = AC_SRC_ALPHA,
        };
        UpdateLayeredWindow(hwnd, IntPtr.Zero, ref dst, ref sz, memDC, ref src, 0, ref blend, ULW_ALPHA);
    }

    public void Dispose()
    {
        Bitmap.Dispose();
        SelectObject(memDC, oldBmp);
        DeleteObject(hBmp);
        DeleteDC(memDC);
    }
}

sealed class Pet : Form
{
    const float W = Config.WindowSize, H = Config.WindowSize;
    const float BaseY = 8;       // 창 바닥에서 스프라이트까지 여백
    const float CloudLift = 12;  // 구름 위에 앉을 때 올라가는 높이

    static readonly Random rng = new();
    static float Rand(float a, float b) => a + (float)rng.NextDouble() * (b - a);

    readonly float scale;              // 화면 배율 (100% = 1, 150% = 1.5)
    readonly LayeredSurface surface;
    readonly Color collar;

    public PointF Pos;                 // 창 왼쪽 위 (논리 단위, 화면 좌표)
    PointF vel;
    public PointF Target;
    public float Speed = 100;
    float dir = 1;
    float tilt;
    public PetState State { get; private set; } = PetState.Hover;
    float stateTime;
    float stateDuration = 2;
    float clock = Rand(0, 10);

    float animPhase;
    float squash = 1;
    float blinkTimer = Rand(2, 5);
    float blinking;
    float glow = 1;
    readonly List<Particle> particles = new();
    float zzzTimer;
    float bubbleAge = float.PositiveInfinity;
    float fade;                        // 0 → 1 서서히 나타나기
    public bool Leaving { get; private set; }

    PointF dragOffset, dragStart;
    bool mouseIsDown;
    readonly List<(PointF p, double t)> dragSamples = new();
    static readonly Stopwatch clockWatch = Stopwatch.StartNew();

    public Action<Pet>? OnRemove;

    public Pet(Color collar, PointF origin, float scale)
    {
        this.collar = collar;
        this.scale = scale;
        Pos = origin;
        dir = rng.Next(2) == 0 ? 1 : -1;

        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        TopMost = true;
        Text = "루돌프";
        int size = (int)Math.Ceiling(W * scale);
        surface = new LayeredSurface(size);
        Bounds = new Rectangle(PhysX(Pos.X), PhysX(Pos.Y), size, size);
    }

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST;
            return cp;
        }
    }

    protected override bool ShowWithoutActivation => true;

    // 레이어드 창은 UpdateLayeredWindow로만 그린다
    protected override void OnPaintBackground(PaintEventArgs e) { }
    protected override void OnPaint(PaintEventArgs e) { }

    int PhysX(float v) => (int)Math.Round(v * scale);

    static PointF MouseLogical(float scale)
    {
        var m = Cursor.Position;
        return new PointF(m.X / scale, m.Y / scale);
    }

    // MARK: 화면 영역

    Screen CurrentScreen
    {
        get
        {
            var c = new Point(PhysX(Pos.X + W / 2), PhysX(Pos.Y + H - 40));
            return Screen.FromPoint(c);   // 화면 밖이면 가장 가까운 모니터
        }
    }

    /// 창 원점이 움직일 수 있는 범위 (루돌프 몸이 작업 영역 안에 있도록)
    public static RectangleF AreaOf(Screen screen, float scale)
    {
        var wa = screen.WorkingArea;
        float left = wa.Left / scale, top = wa.Top / scale, right = wa.Right / scale, bottom = wa.Bottom / scale;
        float side = (W - Sprites.Width) / 2 - 4;
        float minY = top - H + (BaseY + Sprites.Height + CloudLift + 6);
        float maxY = bottom + BaseY - H;
        return new RectangleF(left - side, minY, (right - left) - W + side * 2, Math.Max(10, maxY - minY));
    }

    RectangleF Area => AreaOf(CurrentScreen, scale);

    PointF RandomTarget()
    {
        var a = Area;
        for (int i = 0; i < 10; i++)
        {
            double roll = rng.NextDouble();
            PointF p;
            if (roll < 0.3) p = new PointF(Rand(a.Left, a.Right), Pos.Y);                          // 옆으로
            else if (roll < 0.5) p = new PointF(Pos.X, Rand(a.Top, a.Bottom));                     // 위아래로
            else p = new PointF(Rand(a.Left, a.Right), Rand(a.Top, a.Bottom));                      // 대각선
            var c = new PointF(Math.Clamp(p.X, a.Left, a.Right), Math.Clamp(p.Y, a.Top, a.Bottom));
            if (Hypot(c.X - Pos.X, c.Y - Pos.Y) > 120) return c;
        }
        return new PointF(a.Left + a.Width / 2, a.Top + a.Height / 2);
    }

    static float Hypot(float x, float y) => MathF.Sqrt(x * x + y * y);

    // MARK: 상태

    public void SetState(PetState s, float? duration = null)
    {
        State = s;
        stateTime = 0;
        switch (s)
        {
            case PetState.Fly: Target = RandomTarget(); Speed = Rand(Config.FlySpeedMin, Config.FlySpeedMax); stateDuration = 20; break;
            case PetState.Hover: stateDuration = duration ?? Rand(1.5f, 4); break;
            case PetState.Rest: stateDuration = duration ?? Rand(4, 8); break;
            case PetState.Sleep: stateDuration = duration ?? Rand(10, 25); break;
            default: stateDuration = float.PositiveInfinity; break;
        }
    }

    void PickNext()
    {
        double r = rng.NextDouble();
        if (r < 0.6) SetState(PetState.Fly);
        else if (r < 0.82) SetState(PetState.Hover);
        else if (r < 0.93) SetState(PetState.Rest);
        else SetState(PetState.Sleep);
    }

    // MARK: 매 프레임

    public void Tick(float dt)
    {
        if (IsDisposed) return;
        // 마우스 업 메시지를 놓친 경우(캡처를 다른 창이 가져감 등) 드래그를 정리
        if (mouseIsDown && (MouseButtons & MouseButtons.Left) == 0) FinishPress(allowPoke: false);
        stateTime += dt;
        clock += dt;
        var a = Area;

        switch (State)
        {
            case PetState.Fly:
            {
                float dx = Target.X - Pos.X, dy = Target.Y - Pos.Y;
                float d = Hypot(dx, dy);
                float want = Speed * Math.Min(1, d / 90);            // 도착할 때 살살 감속
                float ddx = d > 0.5f ? dx / d * want : 0, ddy = d > 0.5f ? dy / d * want : 0;
                float k = Math.Min(1, dt * 2.5f);                     // 부드럽게 방향 전환
                vel.X += (ddx - vel.X) * k;
                vel.Y += (ddy - vel.Y) * k;
                Pos.X += vel.X * dt;
                Pos.Y += vel.Y * dt;
                animPhase += dt * (5 + Hypot(vel.X, vel.Y) / 18);
                if (d < 8 || stateTime > stateDuration) PickNext();
                break;
            }
            case PetState.Hover:
            case PetState.Rest:
            case PetState.Sleep:
            {
                float damp = MathF.Pow(0.03f, dt);
                vel.X *= damp; vel.Y *= damp;
                Pos.X += vel.X * dt;
                Pos.Y += vel.Y * dt;
                if (State == PetState.Hover) FaceMouse();
                if (State == PetState.Sleep)
                {
                    zzzTimer -= dt;
                    if (zzzTimer <= 0)
                    {
                        zzzTimer = 1.2f;
                        Spawn(Sprites.Zzz, Sprites.Hex(0x7A8CA8), 2, W / 2 + dir * 24, 72, dir * 8, 22, 2.2f);
                    }
                }
                if (stateTime > stateDuration)
                {
                    if (State == PetState.Sleep) SetState(PetState.Hover, 1); else PickNext();
                }
                break;
            }
            case PetState.Glide:
            {
                Pos.X += vel.X * dt;
                Pos.Y += vel.Y * dt;
                float damp = MathF.Pow(0.25f, dt);
                vel.X *= damp; vel.Y *= damp;
                if (Pos.X < a.Left) { Pos.X = a.Left; vel.X = Math.Abs(vel.X) * 0.6f; }
                if (Pos.X > a.Right) { Pos.X = a.Right; vel.X = -Math.Abs(vel.X) * 0.6f; }
                if (Pos.Y < a.Top) { Pos.Y = a.Top; vel.Y = Math.Abs(vel.Y) * 0.6f; }
                if (Pos.Y > a.Bottom) { Pos.Y = a.Bottom; vel.Y = -Math.Abs(vel.Y) * 0.6f; }
                animPhase += dt * 6;
                if (Hypot(vel.X, vel.Y) < 25) SetState(PetState.Hover, Rand(0.8f, 2));
                break;
            }
            case PetState.Dragged:
                animPhase += dt * 8;
                break;
        }

        // 화면 밖으로 안 나가게 (드래그 중 제외)
        if (State != PetState.Dragged)
        {
            Pos.X = Math.Clamp(Pos.X, a.Left, a.Right);
            Pos.Y = Math.Clamp(Pos.Y, a.Top, a.Bottom);
        }
        if ((State == PetState.Fly || State == PetState.Glide) && Math.Abs(vel.X) > 12) dir = vel.X > 0 ? 1 : -1;

        // 위로 날면 고개 들고, 아래로 날면 숙이기 (화면 y는 아래가 +라서 부호 반전)
        float wantTilt = (State == PetState.Fly || State == PetState.Glide)
            ? Math.Clamp(MathF.Atan2(-vel.Y, Math.Abs(vel.X) + 60), -0.3f, 0.3f) : 0;
        tilt += (wantTilt - tilt) * Math.Min(1, dt * 6);

        squash += (1 - squash) * Math.Min(1, dt * 10);

        blinkTimer -= dt;
        if (blinkTimer <= 0) { blinking = 0.15f; blinkTimer = Rand(2, 6); }
        if (blinking > 0) blinking -= dt;
        glow += dt;
        bubbleAge += dt;

        for (int i = 0; i < particles.Count; i++)
        {
            var p = particles[i];
            p.Age += dt;
            p.X += p.VX * dt;
            p.Y += p.VY * dt;
            particles[i] = p;
        }
        particles.RemoveAll(p => p.Age >= p.Life);

        // 서서히 나타나기 / 사라지기
        if (Leaving)
        {
            fade -= dt * 2.5f;
            if (fade <= 0) { OnRemove?.Invoke(this); Close(); return; }
        }
        else if (fade < 1)
        {
            fade = Math.Min(1, fade + dt * 2);
        }

        Render();
    }

    void Render()
    {
        using (var g = Graphics.FromImage(surface.Bitmap))
        {
            g.Clear(Color.Transparent);
            g.ScaleTransform(scale, scale);
            Draw(g);
        }
        byte alpha = (byte)Math.Clamp((int)Math.Round(fade * 255), 0, 255);
        surface.Present(Handle, PhysX(Pos.X), PhysX(Pos.Y), alpha);
    }

    void FaceMouse()
    {
        float mx = MouseLogical(scale).X - (Pos.X + W / 2);
        if (Math.Abs(mx) > 30) dir = mx > 0 ? 1 : -1;
    }

    void Spawn(string[] sprite, Color color, float scale, float x, float y, float vx, float vy, float life)
    {
        particles.Add(new Particle { Sprite = sprite, Color = color, Scale = scale, X = x, Y = y, VX = vx, VY = vy, Life = life });
    }

    public void SparkleBurst()
    {
        for (int i = 0; i < 8; i++)
        {
            float ang = i / 8f * MathF.PI * 2;
            Spawn(Sprites.Sparkle, Sprites.Hex(0xFFD54A), 2,
                  W / 2 - 5 + MathF.Cos(ang) * 20, 40 + MathF.Sin(ang) * 16,
                  MathF.Cos(ang) * 50, MathF.Sin(ang) * 40, 0.9f);
        }
    }

    // MARK: 마우스

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.Button == MouseButtons.Right) { ShowMenu(); return; }
        if (e.Button != MouseButtons.Left) return;
        mouseIsDown = true;
        Capture = true;
        var m = MouseLogical(scale);
        dragOffset = new PointF(m.X - Pos.X, m.Y - Pos.Y);
        dragStart = m;
        dragSamples.Clear();
        dragSamples.Add((m, clockWatch.Elapsed.TotalSeconds));
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (!mouseIsDown) return;
        var m = MouseLogical(scale);
        if (State != PetState.Dragged)
        {
            if (Hypot(m.X - dragStart.X, m.Y - dragStart.Y) <= 3) return;
            SetState(PetState.Dragged);
        }
        Pos = new PointF(m.X - dragOffset.X, m.Y - dragOffset.Y);
        dragSamples.Add((m, clockWatch.Elapsed.TotalSeconds));
        if (dragSamples.Count > 6) dragSamples.RemoveAt(0);
        Render();
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (e.Button == MouseButtons.Left) FinishPress(allowPoke: true);
    }

    /// 마우스를 놓았을 때: 드래그였으면 던지기, 아니면 클릭(poke)
    void FinishPress(bool allowPoke)
    {
        if (!mouseIsDown) return;
        mouseIsDown = false;
        Capture = false;
        if (State == PetState.Dragged)
        {
            vel = PointF.Empty;
            if (dragSamples.Count >= 2)
            {
                var f = dragSamples[0];
                var l = dragSamples[^1];
                if (l.t - f.t > 0.001)
                {
                    float t = (float)(l.t - f.t);
                    float vx = (l.p.X - f.p.X) / t, vy = (l.p.Y - f.p.Y) / t;
                    float sp = Hypot(vx, vy);
                    if (sp > Config.MaxThrow) { vx *= Config.MaxThrow / sp; vy *= Config.MaxThrow / sp; }
                    vel = new PointF(vx, vy);
                }
            }
            if (Hypot(vel.X, vel.Y) > 60) SetState(PetState.Glide); else SetState(PetState.Hover);
        }
        else if (allowPoke)
        {
            Poke();
        }
    }

    /// 클릭: 멈춰서 크리스마스 D-day 말풍선 + 하트 + 코 반짝
    void Poke()
    {
        SetState(PetState.Hover, Config.BubbleDuration);
        vel = new PointF(0, -90);   // 살짝 폴짝 (위쪽)
        squash = 0.85f;
        glow = 0;
        bubbleAge = 0;
        FaceMouse();
        for (int i = 0; i < 3; i++)
        {
            Spawn(Sprites.Heart, Sprites.Hex(0xFF5C8A), 2.4f,
                  W / 2 - 6 + (i - 1) * 22, 62, (i - 1) * 20, Rand(25, 40), 1.2f);
        }
    }

    void ShowMenu()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add(State == PetState.Sleep ? "깨우기" : "재우기", null, (_, _) =>
        {
            if (State == PetState.Sleep) SetState(PetState.Hover, 1); else SetState(PetState.Sleep, 60);
        });
        menu.Items.Add("북극으로 보내기", null, (_, _) => SendHome());
        menu.Closed += (_, _) => BeginInvoke(menu.Dispose);
        menu.Show(Cursor.Position);
    }

    public void SendHome()
    {
        if (Leaving) return;
        Leaving = true;
        SparkleBurst();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            surface.Dispose();
            foreach (var b in brushes.Values) b.Dispose();
            brushes.Clear();
        }
        base.Dispose(disposing);
    }

    // MARK: 그리기

    Pose CurrentPose
    {
        get
        {
            Pose p = State switch
            {
                PetState.Fly => Hypot(vel.X, vel.Y) > 25 ? Sprites.Run[(int)animPhase % 4] : Sprites.Stand,
                PetState.Hover => Sprites.Stand,
                PetState.Rest => new Pose(lying: true),
                PetState.Sleep => new Pose(lying: true, eyesClosed: true),
                PetState.Glide => Sprites.Tuck,
                _ => Sprites.Dangle[(int)animPhase % 2],
            };
            if (blinking > 0) p.EyesClosed = true;
            return p;
        }
    }

    bool OnCloud => State == PetState.Rest || State == PetState.Sleep;

    readonly Dictionary<int, SolidBrush> brushes = new();
    SolidBrush BrushOf(Color c)
    {
        int k = c.ToArgb();
        if (!brushes.TryGetValue(k, out var b)) { b = new SolidBrush(c); brushes[k] = b; }
        return b;
    }

    static Color WithAlpha(Color c, float a) =>
        Color.FromArgb(Math.Clamp((int)Math.Round(a * c.A), 0, 255), c.R, c.G, c.B);

    /// 맥(아래가 0)의 y를 창(위가 0)의 사각형 위치로
    static RectangleF Up(float x, float yUp, float w, float h) => new(x, H - yUp - h, w, h);

    void Draw(Graphics g)
    {
        float px = Config.Px;
        float floatY = State == PetState.Dragged ? 0 : MathF.Round(MathF.Sin(clock * 2.4f) * 3, MidpointRounding.AwayFromZero);   // 둥실둥실
        float sx = MathF.Round((W - Sprites.Width) / 2);
        float sy = BaseY + floatY + (OnCloud ? CloudLift : 0);   // 스프라이트 바닥 (아래에서부터)

        var grid = Sprites.Frame(CurrentPose);
        bool flip = dir < 0;

        g.PixelOffsetMode = PixelOffsetMode.Half;
        var saved = g.Save();
        float bottomDown = H - sy;
        g.TranslateTransform(sx + Sprites.Width / 2, bottomDown - Sprites.Height / 2);
        g.RotateTransform(-tilt * dir * 180 / MathF.PI);
        g.TranslateTransform(0, Sprites.Height / 2);
        g.ScaleTransform(squash, 1 / squash);
        g.TranslateTransform(-Sprites.Width / 2, -Sprites.Height);

        RectangleF Cell(int r, int c)
        {
            int x = flip ? Sprites.Cols - 1 - c : c;
            return new RectangleF(x * px, r * px, px, px);
        }

        // 코 불빛
        float pulse = 0.18f + 0.12f * MathF.Sin(glow * 3) + Math.Max(0, 0.5f - glow);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var glowBrush = new SolidBrush(Color.FromArgb(Math.Clamp((int)(pulse * 255), 0, 255), 255, 51, 51)))
        {
            for (int r = 0; r < Sprites.Rows; r++)
                for (int c = 0; c < Sprites.Cols; c++)
                {
                    if (grid[r][c] != 'R') continue;
                    var cr = Cell(r, c);
                    const float rad = 10;
                    float mx = cr.X + cr.Width / 2, my = cr.Y + cr.Height / 2;
                    g.FillEllipse(glowBrush, mx - rad, my - rad, rad * 2, rad * 2);
                }
        }

        g.SmoothingMode = Math.Abs(tilt) > 0.02f ? SmoothingMode.AntiAlias : SmoothingMode.None;   // 기울어질 땐 계단 현상 줄이기
        for (int r = 0; r < Sprites.Rows; r++)
            for (int c = 0; c < Sprites.Cols; c++)
            {
                if (Sprites.ColorOf(grid[r][c], collar) is not Color col) continue;
                var rect = Cell(r, c);
                rect.Inflate(0.25f, 0.25f);
                g.FillRectangle(BrushOf(col), rect);
            }
        g.Restore(saved);
        g.SmoothingMode = SmoothingMode.None;

        // 구름
        if (OnCloud)
        {
            int rows = Sprites.Cloud.Length;
            float cw = Sprites.Cloud[0].Length * px;
            float cx = MathF.Round((W - cw) / 2);
            float cy = BaseY + floatY - 2;
            for (int r = 0; r < rows; r++)
                for (int c = 0; c < Sprites.Cloud[r].Length; c++)
                {
                    if (Sprites.CloudColor(Sprites.Cloud[r][c]) is not Color col) continue;
                    g.FillRectangle(BrushOf(col), Up(cx + c * px, cy + (rows - 1 - r) * px, px, px));
                }
        }

        // 파티클
        foreach (var p in particles)
        {
            float a = Math.Max(0, 1 - p.Age / p.Life);
            using var brush = new SolidBrush(WithAlpha(p.Color, a));
            float s = p.Scale, h = p.Sprite.Length;
            for (int r = 0; r < p.Sprite.Length; r++)
                for (int c = 0; c < p.Sprite[r].Length; c++)
                {
                    if (p.Sprite[r][c] != 'X') continue;
                    g.FillRectangle(brush, Up(MathF.Round(p.X + c * s), MathF.Round(p.Y + floatY + (h - 1 - r) * s), s, s));
                }
        }

        if (bubbleAge < Config.BubbleDuration)
            DrawBubble(g, sy + Sprites.Height - 2);
    }

    static readonly Font smallFont = new("Malgun Gothic", 11f, FontStyle.Bold, GraphicsUnit.Pixel);
    static readonly Font bigAsciiFont = new("Consolas", 22f, FontStyle.Bold, GraphicsUnit.Pixel);
    static readonly Font bigKoreanFont = new("Malgun Gothic", 15f, FontStyle.Bold, GraphicsUnit.Pixel);
    static readonly StringFormat typo = StringFormat.GenericTypographic;

    /// 픽셀 말풍선: 크리스마스 D-day
    void DrawBubble(Graphics g, float bottomUp)
    {
        var (small, big) = Sprites.ChristmasText();
        var bigFont = big.Length > 6 ? bigKoreanFont : bigAsciiFont;

        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        var z1 = g.MeasureString(small, smallFont, PointF.Empty, typo);
        var z2 = g.MeasureString(big, bigFont, PointF.Empty, typo);
        float bw = MathF.Round(Math.Max(z1.Width, z2.Width) + 18);
        float bh = MathF.Round(z1.Height + z2.Height + 10);

        // 등장/퇴장 애니메이션
        float popIn = Math.Min(1, bubbleAge / 0.15f);
        float fadeOut = Math.Min(1, (Config.BubbleDuration - bubbleAge) / 0.3f);
        float s = 0.7f + 0.3f * popIn;
        float alpha = Math.Clamp(Math.Min(popIn, fadeOut), 0, 1);

        float cx = W / 2;
        const float tailH = 6;
        float byUp = bottomUp + tailH;
        float by = H - byUp;   // 말풍선 아래쪽 경계 (창 좌표, 위가 0)

        var saved = g.Save();
        g.TranslateTransform(cx, by);
        g.ScaleTransform(s, s);
        g.TranslateTransform(-cx, -by);

        var dark = new SolidBrush(WithAlpha(Sprites.Hex(0x3A2213), alpha));
        var paper = new SolidBrush(WithAlpha(Sprites.Hex(0xFFFDF6), alpha));
        var red = new SolidBrush(WithAlpha(Sprites.Hex(0xD62828), alpha));
        try
        {
            float x = MathF.Round(cx - bw / 2);
            void Blob(float inset, Brush b)
            {
                var r = new RectangleF(x, by - bh, bw, bh);
                r.Inflate(-inset, -inset);
                g.FillRectangle(b, r.X + 3, r.Y, r.Width - 6, r.Height);   // 계단식 모서리
                g.FillRectangle(b, r.X, r.Y + 3, r.Width, r.Height - 6);
            }

            // 맥 버전의 CGContext.setAlpha처럼 칠할 때마다 알파 적용
            Blob(0, dark);
            Blob(3, paper);
            // 꼬리
            g.FillRectangle(dark, cx - 6, by, 12, 3);
            g.FillRectangle(dark, cx - 3, by + 3, 6, 3);
            g.FillRectangle(paper, cx - 3, by - 3.5f, 6, 4);
            g.FillRectangle(paper, cx - 3, by, 6, 3);
            g.FillRectangle(dark, cx - 6, by, 3, 3);
            g.FillRectangle(dark, cx + 3, by, 3, 3);

            g.DrawString(big, bigFont, red, MathF.Round(cx - z2.Width / 2), by - 4 - z2.Height, typo);
            g.DrawString(small, smallFont, dark, MathF.Round(cx - z1.Width / 2), by - 4 - z2.Height + 1 - z1.Height, typo);
        }
        finally
        {
            dark.Dispose(); paper.Dispose(); red.Dispose();
            g.Restore(saved);
        }
    }

    /// 트레이 아이콘: 루돌프 얼굴 부분만 잘라서 32x32로
    public static Bitmap RenderIcon(int size = 32)
    {
        var grid = Sprites.Frame(Sprites.Stand);
        const int r0 = 3, c0 = 12, n = 14;   // 뿔 + 얼굴 + 코 영역
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.Clear(Color.Transparent);
        float cell = (float)Math.Floor(size / (float)n);
        float off = (size - cell * n) / 2;
        for (int r = 0; r < n; r++)
            for (int c = 0; c < n; c++)
            {
                if (Sprites.ColorOf(grid[r0 + r][c0 + c], Sprites.Hex(0x2F8F46)) is not Color col) continue;
                using var b = new SolidBrush(col);
                g.FillRectangle(b, off + c * cell, off + r * cell, cell, cell);
            }
        return bmp;
    }
}
