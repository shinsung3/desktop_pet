using System.Diagnostics;
using System.Reflection;

namespace Rudolph;

static class Program
{
    [STAThread]
    static void Main()
    {
        // 이미 켜져 있으면 트레이 아이콘이 두 개 생기지 않게 그냥 종료
        using var mutex = new Mutex(true, @"Local\DesktopPet.Rudolph", out bool first);
        if (!first) return;

        Application.SetHighDpiMode(HighDpiMode.SystemAware);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new PetApp());
    }
}

/// 트레이 아이콘 + 루돌프들 + 60fps 타이머
sealed class PetApp : ApplicationContext
{
    readonly List<Pet> pets = new();
    readonly NotifyIcon tray;
    readonly System.Windows.Forms.Timer timer;
    readonly Stopwatch watch = Stopwatch.StartNew();
    readonly Icon trayIcon;
    double lastTick;
    readonly float scale;

    // 루돌프마다 목걸이 색만 다르게
    static readonly Color[] collars =
    {
        Sprites.Hex(0x2F8F46), Sprites.Hex(0xC8202A), Sprites.Hex(0x2E6FD8), Sprites.Hex(0x8A44C8), Sprites.Hex(0xF08A24),
    };

    public PetApp()
    {
        using (var g = Graphics.FromHwnd(IntPtr.Zero)) scale = Math.Max(1f, g.DpiX / 96f);

        var menu = new ContextMenuStrip();
        menu.Items.Add("루돌프 추가", null, (_, _) => AddPet());
        menu.Items.Add("모두 불러오기", null, (_, _) => Summon());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("종료", null, (_, _) => Quit());

        using (var bmp = Pet.RenderIcon(32))
        {
            IntPtr h = bmp.GetHicon();
            trayIcon = (Icon)Icon.FromHandle(h).Clone();
        }
        tray = new NotifyIcon
        {
            Icon = trayIcon,
            Text = "루돌프",
            ContextMenuStrip = menu,
            Visible = true,
        };
        // 왼쪽 클릭으로도 메뉴 열기 (맥 메뉴바처럼)
        tray.MouseUp += (_, e) =>
        {
            if (e.Button != MouseButtons.Left) return;
            typeof(NotifyIcon).GetMethod("ShowContextMenu", BindingFlags.Instance | BindingFlags.NonPublic)
                ?.Invoke(tray, null);
        };

        AddPet();

        Native.timeBeginPeriod(1);
        timer = new System.Windows.Forms.Timer { Interval = 15 };
        timer.Tick += (_, _) => Tick();
        lastTick = watch.Elapsed.TotalSeconds;
        timer.Start();
    }

    void Tick()
    {
        double now = watch.Elapsed.TotalSeconds;
        float dt = (float)Math.Min(now - lastTick, 1.0 / 20);
        lastTick = now;
        foreach (var p in pets.ToArray()) p.Tick(dt);
    }

    /// 화면 아무 곳에 반짝이며 스르륵 나타남
    void AddPet()
    {
        var a = Pet.AreaOf(Screen.PrimaryScreen ?? Screen.AllScreens[0], scale);
        var rng = Random.Shared;
        var p0 = new PointF(a.Left + (float)rng.NextDouble() * a.Width, a.Top + (float)rng.NextDouble() * a.Height);
        var pet = new Pet(collars[pets.Count % collars.Length], p0, scale);
        pet.SetState(PetState.Hover, 1.2f);
        pet.SparkleBurst();
        pet.OnRemove = p => pets.Remove(p);
        pets.Add(pet);
        pet.Show();
        pet.Tick(0);
    }

    /// 루돌프들이 커서 쪽으로 날아옴
    void Summon()
    {
        var c = Cursor.Position;
        float mx = c.X / scale, my = c.Y / scale;
        var rng = Random.Shared;
        foreach (var p in pets)
        {
            if (p.Leaving) continue;
            p.SetState(PetState.Fly);
            p.Target = new PointF(mx - Config.WindowSize / 2 + (float)(rng.NextDouble() * 160 - 80),
                                  my - (Config.WindowSize - 40) + (float)(rng.NextDouble() * 80 - 40));
            p.Speed = 320;
        }
    }

    void Quit()
    {
        timer.Stop();
        tray.Visible = false;
        foreach (var p in pets.ToArray()) p.Close();
        ExitThread();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            timer.Dispose();
            tray.Dispose();
            trayIcon.Dispose();
            Native.timeEndPeriod(1);
        }
        base.Dispose(disposing);
    }
}
