using System.Drawing;

namespace Rudolph;

// 맥 버전(Rudolph/main.swift)의 픽셀 데이터를 그대로 옮긴 것.
// 이 파일은 GDI+ 객체를 쓰지 않는다(Color 구조체만 사용).

static class Config
{
    public const float Px = 3;                  // 픽셀 1칸 = 화면 3pt(논리 단위)
    public const float WindowSize = 170;        // 펫 창 크기 (말풍선/하트 공간 포함)
    public const float FlySpeedMin = 70, FlySpeedMax = 150;   // 날아다니는 속도 (pt/s)
    public const float MaxThrow = 2200;         // 던지기 최대 속도
    public const float BubbleDuration = 4;      // 말풍선 표시 시간 (초)
}

enum PetState { Fly, Hover, Rest, Sleep, Glide, Dragged }

struct Pose
{
    static readonly int[] noLegs = { 0, 0, 0, 0 };
    readonly int[]? legs;
    public int[] Legs => legs ?? noLegs;   // 다리 끝 x 이동량 [뒷다리(먼쪽), 앞다리(먼쪽), 뒷다리, 앞다리]
                                           // (new Pose()는 생성자를 건너뛰어 null이 될 수 있음)
    public int Bob;         // 몸이 위로 뜨는 칸 수
    public int Lift;        // 발이 올라가는 칸 수
    public bool Lying;
    public bool EyesClosed;

    public Pose(int[]? legs = null, int bob = 0, int lift = 0, bool lying = false, bool eyesClosed = false)
    {
        this.legs = legs;
        Bob = bob; Lift = lift; Lying = lying; EyesClosed = eyesClosed;
    }
}

static class Sprites
{
    // 오른쪽을 보는 루돌프 몸통 (24 x 16). 외곽선은 코드에서 자동으로 둘러줌.
    // A 뿔  B 갈색  L 밝은 갈색  E 눈  R 빨간 코  r 코 하이라이트  W 흰 꼬리  G 목걸이  Y 방울
    public static readonly string[] Body =
    {
        "..............A..A...A..",
        "..............AA.A..AA..",
        "...............AAA.AA...",
        ".................A.A....",
        ".................A.A....",
        "...............BBBBB....",
        "............BBBBBBBBB...",
        "..............BBBBEBB...",
        "..............BBBBELLLRr",
        ".............BBBBBLLLLRR",
        ".............BBBBLLLL...",
        ".WWBBBBBBBBBBBBBB.......",
        "..WBBBBBBBBBBGGGG.......",
        "...BBBBBBBBBBBBYB.......",
        "...BBBLLLLLLLLBBB.......",
        "....BBLLLLLLLLBB........",
    };

    public const int Cols = 26;     // 24 + 외곽선 여백 2
    public const int Rows = 27;     // 폴짝 뛸 때 뿔이 안 잘리도록 위쪽 여백 포함
    public const int Ground = 25;   // 발굽 줄
    public static float Width => Cols * Config.Px;
    public static float Height => Rows * Config.Px;

    // 하늘을 달리는 4프레임 (갤럽)
    public static readonly Pose[] Run =
    {
        new(new[] { -3, 3, -2, 2 }, 0, 0),
        new(new[] { -1, 2, 1, 1 }, 1, 1),
        new(new[] { 2, -2, 3, -1 }, 2, 2),
        new(new[] { 1, 0, 0, -1 }, 1, 0),
    };
    public static readonly Pose Stand = new();
    public static readonly Pose Tuck = new(new[] { 2, -2, 3, -1 }, 0, 2);
    public static readonly Pose[] Dangle = { new(new[] { -1, 1, 1, -1 }), new(new[] { 1, -1, -1, 1 }) };

    static readonly Dictionary<string, char[][]> cache = new();

    public static char[][] Frame(Pose p)
    {
        string key = $"{string.Join(",", p.Legs)}|{p.Bob}|{p.Lift}|{p.Lying}|{p.EyesClosed}";
        if (cache.TryGetValue(key, out var cached)) return cached;

        var g = new char[Rows][];
        for (int r = 0; r < Rows; r++) g[r] = Enumerable.Repeat('.', Cols).ToArray();
        int top = p.Lying ? 9 : 4 - p.Bob;

        if (!p.Lying)
        {
            (int hx, char ch)[] hips = { (4, 'D'), (13, 'D'), (6, 'B'), (15, 'B') };
            int start = top + 16, end = Ground - p.Lift;
            if (end >= start)
            {
                for (int i = 0; i < hips.Length; i++)
                {
                    int n = Math.Max(1, end - start);
                    for (int r = start; r <= end; r++)
                    {
                        // Swift의 .rounded()는 0.5를 0에서 먼 쪽으로 반올림
                        int x = hips[i].hx + 1 + (int)Math.Round((double)p.Legs[i] * (r - start) / n, MidpointRounding.AwayFromZero);
                        g[r][x] = r == end ? 'H' : hips[i].ch;
                    }
                }
            }
        }
        else
        {
            foreach (int c in new[] { 5, 6, 16, 17 }) g[Ground][c] = 'H';
        }

        for (int r = 0; r < Body.Length; r++)
            for (int c = 0; c < Body[r].Length; c++)
                if (Body[r][c] != '.') g[r + top][c + 1] = Body[r][c];

        if (p.EyesClosed)
        {
            g[top + 7][19] = 'B';
            g[top + 8][18] = 'k'; g[top + 8][19] = 'k';
        }

        // 자동 외곽선
        var src = g.Select(row => (char[])row.Clone()).ToArray();
        for (int r = 0; r < Rows; r++)
        {
            for (int c = 0; c < Cols; c++)
            {
                if (src[r][c] != '.') continue;
                bool near = (r > 0 && src[r - 1][c] != '.') || (r < Rows - 1 && src[r + 1][c] != '.')
                         || (c > 0 && src[r][c - 1] != '.') || (c < Cols - 1 && src[r][c + 1] != '.');
                if (near) g[r][c] = 'K';
            }
        }
        cache[key] = g;
        return g;
    }

    public static Color? ColorOf(char ch, Color collar) => ch switch
    {
        'K' => Hex(0x3A2213),
        'B' => Hex(0x9B5D33),
        'D' => Hex(0x6E3F22),
        'L' => Hex(0xE0B07A),
        'A' => Hex(0xD8B878),
        'W' => Hex(0xFFF6E8),
        'E' or 'k' => Hex(0x1B1B1B),
        'R' => Hex(0xE8282B),
        'r' => Hex(0xFFA0A0),
        'G' => collar,
        'Y' => Hex(0xF4C542),
        'H' => Hex(0x2B1A10),
        _ => null,
    };

    // 쉬거나 잘 때 올라타는 구름 (30 x 8)
    public static readonly string[] Cloud =
    {
        ".........OOOO.........OOO.....",
        "...OOO..OWWWWO..OOO..OWWWO....",
        "..OWWWOOWWWWWWOOWWWOOWWWWWOO..",
        ".O" + new string('W', 26) + "O.",
        "O" + new string('W', 28) + "O",
        "OSS" + new string('W', 23) + "SSSO",
        ".O" + new string('S', 26) + "O.",
        ".." + new string('O', 26) + "..",
    };

    public static Color? CloudColor(char ch) => ch switch
    {
        'O' => Hex(0x8A9BB5),
        'W' => Hex(0xFFFFFF),
        'S' => Hex(0xDCE5F2),
        _ => null,
    };

    // 작은 파티클
    public static readonly string[] Heart = { "XX.XX", "XXXXX", "XXXXX", ".XXX.", "..X.." };
    public static readonly string[] Zzz = { "XXXX", "..X.", ".X..", "XXXX" };
    public static readonly string[] Sparkle = { "..X..", "..X..", "XXXXX", "..X..", "..X.." };

    public static Color Hex(int v) => Color.FromArgb(255, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);

    /// 크리스마스까지 남은 날 → (윗줄, 큰 글씨)
    public static (string small, string big) ChristmasText(DateTime? now = null)
    {
        var today = (now ?? DateTime.Now).Date;
        var xmas = new DateTime(today.Year, 12, 25);
        if (today > xmas) xmas = new DateTime(today.Year + 1, 12, 25);
        int days = (xmas - today).Days;
        return days switch
        {
            0 => ("오늘은 12월 25일!", "메리 크리스마스!"),
            1 => ("크리스마스 이브! 내일이에요", "D-1"),
            _ => ("크리스마스(12/25)까지", $"D-{days}"),
        };
    }
}
