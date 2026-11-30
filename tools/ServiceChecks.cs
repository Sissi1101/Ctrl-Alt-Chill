using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using CtrlAltChill;
using Windows.Graphics.Imaging;

internal static class ServiceChecks
{
    private static int Main(string[] args)
    {
        try
        {
            TestPoseSequence();
            TestDeskPoseSequence();
            TestDeskRestPresence();
            TestFullBodyRestPresence();
            TestOnlineQuoteData();
            TestOnlineTipsData();
            Task.Run(new Func<Task>(TestEmbeddedModel)).GetAwaiter().GetResult();
            if (args.Length > 0 && args[0] == "--online")
            {
                var first = OnlineQuotes.FetchAsync().GetAwaiter().GetResult();
                var next = OnlineQuotes.FetchAsync().GetAwaiter().GetResult();
                Assert(first != null && next != null && first.Text != next.Text &&
                    !String.IsNullOrEmpty(first.SourceUrl) && !String.IsNullOrEmpty(next.SourceUrl),
                    "Two live web searches yield different topical excerpts with original page links");
                var request = OnlineTips.FetchAsync();
                Assert(Object.ReferenceEquals(request, OnlineTips.FetchAsync()), "Office guidance shares in-flight requests");
                var tips = request.GetAwaiter().GetResult();
                Assert(tips.Any(tip => tip.Source == "英国 HSE") && tips.Any(tip => tip.Source == "美国 NIH"),
                    "Live HSE and NIH pages yield attributed office activities (" + tips.Length + " total)");
                Assert(Object.ReferenceEquals(request, OnlineTips.FetchAsync()), "Recent results are reused between breaks");
            }
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("FAIL: {0} ({1:X8})", error.Message, error.HResult);
            return 1;
        }
    }

    private static void TestPoseSequence()
    {
        var sitting = Pose(false, true);
        var upright = Pose(true, true);
        var partial = Pose(true, false);
        var noBody = new float[51];
        var gate = new StandGate();
        Assert(gate.Observe(noBody, 0) == StandState.FrameBody, "An empty frame cannot count as standing");
        Assert(gate.Observe(upright, 300) == StandState.SitStill, "Upright pose alone does not prove a transition");
        gate.Observe(sitting, 600);
        gate.Observe(sitting, 900);
        Assert(gate.Observe(sitting, 1200) == StandState.StandUp, "A stable seated baseline asks the user to stand");
        Assert(gate.Observe(sitting, 1500) == StandState.StandUp, "Remaining seated cannot start the countdown");
        Assert(gate.Observe(partial, 1800) == StandState.FrameBody, "An occluded ankle prevents confirmation");
        Assert(gate.Observe(upright, 2100) == StandState.HoldStanding, "A single standing sample cannot confirm");
        gate.Observe(noBody, 2400);
        gate.Observe(upright, 2700);
        gate.Observe(upright, 3000);
        gate.Observe(upright, 3300);
        gate.Observe(upright, 3600);
        Assert(gate.Observe(upright, 3900) == StandState.Confirmed, "Standing for a second after sitting confirms the transition");
    }

    private static float[] Pose(bool upright, bool anklesVisible)
    {
        var pose = new float[51];
        Joint(pose, 5, upright ? .54f : .36f, upright ? .30f : .49f);
        Joint(pose, 11, upright ? .54f : .36f, upright ? .49f : .68f);
        Joint(pose, 13, .54f, upright ? .68f : .69f);
        if (anklesVisible) Joint(pose, 15, .54f, .87f);
        return pose;
    }

    private static void TestDeskPoseSequence()
    {
        var seated = DeskPose(0, .22f, .5f);
        var standing = DeskPose(.16f, .20f, .53f);
        var headOnly = (float[])seated.Clone();
        Joint(headOnly, 0, .50f, .37f);
        var cropped = (float[])standing.Clone();
        cropped[2] = 0;
        var oneShoulder = (float[])standing.Clone();
        oneShoulder[6 * 3 + 2] = 0;
        var gate = new DeskStandGate();

        Assert(gate.Observe(oneShoulder, 0) == StandState.FrameBody, "Desk mode requires both shoulders to be visible");
        gate.Observe(seated, 100);
        gate.Observe(seated, 280);
        Assert(gate.Observe(seated, 460) == StandState.SitStill, "Desk mode waits for a stable reference");
        Assert(gate.Observe(seated, 680) == StandState.StandUp, "Sitting normally establishes the desk reference");
        Assert(gate.Observe(DeskPose(.04f, .22f, .5f), 780) == StandState.StandUp &&
            gate.Observe(headOnly, 880) == StandState.StandUp, "Straightening up or moving only the head cannot confirm");
        Assert(gate.Observe(DeskPose(.16f, .35f, .5f), 980) == StandState.StandUp &&
            gate.Observe(DeskPose(.16f, .22f, .68f), 1080) == StandState.StandUp,
            "Leaning toward the camera or shifting sideways cannot confirm");
        var early = DeskPose(.06f, .22f, .5f);
        Assert(gate.Observe(early, 1180) == StandState.Rising, "Shoulders moving together start the transition");
        Assert(gate.Observe(cropped, 1280) == StandState.Confirmed, "A rising user can confirm with their head already above the frame");

        var gone = new float[51];
        gate = PrimeDeskGate(seated);
        Assert(gate.Observe(cropped, 700) == StandState.Rising, "One high frame is evidence but does not immediately confirm");
        Assert(gate.Observe(gone, 800) == StandState.Confirmed, "A definite detected rise followed by immediately leaving starts the break");

        gate = PrimeDeskGate(seated);
        gate.Observe(early, 700);
        oneShoulder[2] = 0;
        Assert(gate.Observe(oneShoulder, 800) == StandState.Confirmed, "A final shoulder can complete a rise that began with both tracked");

        gate = PrimeDeskGate(seated);
        Assert(gate.Observe(gone, 700) == StandState.FrameBody, "Leaving directly from the seated reference never counts as standing");
        Assert(gate.Observe(seated, 2400) == StandState.SitStill, "A long visibility gap discards the previous reference");

        gate = PrimeDeskGate(seated);
        gate.Observe(early, 700);
        Assert(gate.Observe(gone, 800) != StandState.Confirmed && gate.Observe(gone, 1250) == StandState.FrameBody,
            "A small upward motion followed by disappearance cannot confirm");

        gate = PrimeDeskGate(seated);
        gate.Observe(standing, 700);
        gate.Observe(seated, 800);
        Assert(gate.Observe(gone, 900) == StandState.FrameBody, "Sitting back down cancels an incomplete rise");
    }

    private static DeskStandGate PrimeDeskGate(float[] seated, bool trackSitting = false)
    {
        var gate = new DeskStandGate(trackSitting);
        gate.Observe(seated, 0);
        gate.Observe(seated, 200);
        gate.Observe(seated, 400);
        gate.Observe(seated, 600);
        return gate;
    }

    private static void TestDeskRestPresence()
    {
        var seated = DeskPose(0, .22f, .5f);
        var upright = DeskPose(.16f, .22f, .5f);
        upright[2] = 0;
        var away = new float[51];
        var gate = PrimeDeskGate(seated, trackSitting: true);
        gate.Observe(upright, 700);
        Assert(gate.Observe(away, 800) == StandState.Confirmed &&
            gate.Observe(away, 5000) == StandState.Confirmed,
            "A measured rise counts when leaving immediately, and an empty frame does not stop the break");

        gate.Observe(seated, 5100);
        gate.Observe(seated, 5400);
        Assert(gate.Observe(away, 5600) == StandState.Confirmed,
            "A brief return to desk height does not pause the break");
        var sideways = DeskPose(0, .22f, .68f);
        for (int time = 5800; time < 6900; time += 200)
            Assert(gate.Observe(sideways, time) == StandState.Confirmed, "Movement outside the seated position keeps the break running");

        var returned = DeskPose(.014f, .21f, .515f);
        for (int time = 7000; time < 7800; time += 200) gate.Observe(returned, time);
        Assert(gate.Observe(returned, 7800) == StandState.Seated, "A sustained return near the desk seat pauses the break");
        Assert(gate.Observe(away, 11000) == StandState.Seated, "Leaving without a measured rise does not unpause");
        Assert(gate.Observe(upright, 11100) == StandState.Seated &&
            gate.Observe(away, 11200) == StandState.Confirmed, "Standing up and walking away resumes the paused break");
        for (int time = 11500; time < 12300; time += 200) gate.Observe(seated, time);
        Assert(gate.Observe(seated, 12300) == StandState.Seated, "A later return to the seat can pause again");
    }

    private static void TestFullBodyRestPresence()
    {
        var seated = Pose(false, true);
        var upright = Pose(true, true);
        var away = new float[51];
        var gate = new StandGate(trackSitting: true);
        for (int time = 0; time <= 600; time += 200) gate.Observe(seated, time);
        for (int time = 800; time < 1800; time += 200) gate.Observe(upright, time);
        Assert(gate.Observe(upright, 1800) == StandState.Confirmed &&
            gate.Observe(away, 3000) == StandState.Confirmed, "Full-body mode permits leaving after the rise");
        for (int time = 3200; time < 4000; time += 200) gate.Observe(seated, time);
        Assert(gate.Observe(seated, 4000) == StandState.Seated &&
            gate.Observe(away, 5300) == StandState.Seated, "Full-body mode pauses only on a sustained seated pose");
        for (int time = 5500; time < 6500; time += 200) gate.Observe(upright, time);
        Assert(gate.Observe(upright, 6500) == StandState.Confirmed, "Full-body mode resumes once standing is confirmed again");
    }

    private static float[] DeskPose(float rise, float width, float center)
    {
        var pose = new float[51];
        Joint(pose, 0, center, .49f - rise);
        Joint(pose, 5, center - width / 2, .60f - rise);
        Joint(pose, 6, center + width / 2, .60f - rise);
        return pose;
    }

    private static void Joint(float[] pose, int index, float x, float y)
    {
        pose[index * 3] = y;
        pose[index * 3 + 1] = x;
        pose[index * 3 + 2] = .93f;
    }

    private static void TestOnlineQuoteData()
    {
        const string aboutRest = "下班之后，好好休息也是正经事。";
        const string aboutBoundaries = "打工可以认真，别把加班当成努力。";
        const string payload = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"" +
            "Title: 休息很重要\\nURL: https://example.com/office\\nHighlights:\\n" +
            "✨" + aboutRest + "\\n" +
            "下班之后，好好休息也是正经事！\\n" +
            "工作累了就休息，去接杯水吧。\\n" +
            "努力工作的人，必须加班才能好好休息。\\n" +
            "适合发朋友圈的打工人准点下班语录\\n\\n---\\n\\n" +
            "Title: 安心下班\\nURL: https://example.org/after-work\\nText:\\n" +
            "编者推荐：“" + aboutBoundaries + "”\\n" +
            "早晨的云和心情一样明亮。\\n\\n---\\n\\n" +
            "Title: 没有摘录\\nURL: https://example.net/story\\nSummary:\\n工作不是生活的全部。\"}]}}";
        var pool = OnlineQuotes.ReadSearchResponse("event: message\ndata: " + payload + "\n\n");
        Assert(pool.Length == 2 && pool.Any(quote => quote.Text == aboutRest && quote.Source == "example.com") &&
            pool.Any(quote => quote.Text == aboutBoundaries && quote.SourceUrl == "https://example.org/after-work"),
            "Search accepts verbatim short pro-rest excerpts and excludes exercises, grind, headings and summaries");
        var first = OnlineQuotes.Pick(pool);
        var next = OnlineQuotes.Pick(OnlineQuotes.ReadSearchResponse(payload));
        Assert(first.Text != next.Text && OnlineQuotes.Pick(pool) == null,
            "Repeated search excerpts are avoided even when another query returns the same pages");
        Assert(OnlineQuotes.ReadSearchResponse("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":429,\"message\":\"Rate limit\"}}").Length == 0,
            "Search limits and empty results do not replace a local quote");
    }

    private static void TestOnlineTipsData()
    {
        const string hse = "<main><h1>Screen breaks</h1><p>Routines include <em>blinking</em>, " +
            "and focusing eyes on distant&nbsp;objects. <script>vary their posture</script></p></main>";
        var tips = OnlineTips.ReadPage(OnlineTips.HseUrl, hse);
        Assert(tips.Length == 2 && tips.All(tip => tip.Source == "英国 HSE"),
            "Body guidance reads visible source topics and attaches the publisher");
        const string nih = "<section class=\"section grouped-links\"><h4>Shoulder Shrug</h4>" +
            "<h4>Hand Shake</h4><h4>Hand Massage (Note: Perform very gently!)</h4></section><footer>Foot Rotation</footer>";
        tips = OnlineTips.ReadPage(OnlineTips.NihUrl, nih);
        Assert(tips.Length == 3 && tips.All(tip => tip.Source == "美国 NIH"),
            "Office guidance matches approved NIH movements inside the exercise section");
        Assert(OnlineTips.ReadPage(OnlineTips.HseUrl, "<main>Health products and other unapproved content</main>").Length == 0 &&
            OnlineTips.ReadPage("https://example.com", hse).Length == 0 &&
            OnlineTips.ReadPage(OnlineTips.HseUrl, "<nav>include blinking</nav>").Length == 0,
            "Unknown sources and unrelated or out-of-article content cannot supply guidance");
    }

    private static async Task TestEmbeddedModel()
    {
        using (var model = await PoseModel.OpenEmbeddedAsync(CancellationToken.None))
        using (var bitmap = new SoftwareBitmap(BitmapPixelFormat.Bgra8, 320, 240, BitmapAlphaMode.Ignore))
        {
            float[] landmarks = StandCamera.EstimateBitmap(model, bitmap);
            Assert(landmarks.Length == 51 && Array.TrueForAll(landmarks, p => !Single.IsNaN(p) && !Single.IsInfinity(p)),
                "Windows ML loads the embedded model and reads a BGRA frame to produce 17 landmarks");
        }
    }

    private static void Assert(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
        Console.WriteLine("PASS: " + message);
    }
}
