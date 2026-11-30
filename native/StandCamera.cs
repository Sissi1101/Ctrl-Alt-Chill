using System;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using Windows.Foundation.Metadata;
using Windows.Graphics.Imaging;
using Windows.Media;
using Windows.Media.Capture;
using Windows.Media.Capture.Frames;
using Windows.Media.MediaProperties;
using Windows.Storage.Streams;

namespace CtrlAltChill
{
    public sealed class StandCamera
    {
        private readonly CancellationTokenSource stop = new CancellationTokenSource();
        private readonly TaskCompletionSource<StandState> decision =
            new TaskCompletionSource<StandState>(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly TaskCompletionSource<bool> firstStand =
            new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly object frameLock = new object();
        private readonly Func<float[], long, StandState> observe;
        private readonly bool trackSitting;
        private readonly int sampleIntervalMs;
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private long lastSample = -1000;
        private int state = (int)StandState.Starting;

        private StandCamera(bool deskMode, bool trackSitting)
        {
            this.trackSitting = trackSitting;
            observe = deskMode
                ? new Func<float[], long, StandState>(new DeskStandGate(trackSitting).Observe)
                : new StandGate(trackSitting).Observe;
            sampleIntervalMs = deskMode ? 100 : 170;
        }

        public static bool IsSupported
        {
            get
            {
                return Environment.OSVersion.Version.Build >= 17763 &&
                    ApiInformation.IsTypePresent("Windows.AI.MachineLearning.LearningModel") &&
                    ApiInformation.IsTypePresent("Windows.Media.Capture.Frames.MediaFrameReader");
            }
        }

        public StandState State { get { return (StandState)Volatile.Read(ref state); } }
        public Task Completion { get; private set; }

        public static StandCamera Start(bool deskMode)
        {
            return Start(deskMode, null);
        }

        internal static StandCamera Start(bool deskMode, string modelPath, bool trackSitting = false)
        {
            if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
                throw new InvalidOperationException("Camera startup requires the window thread.");
            var camera = new StandCamera(deskMode, trackSitting);
            camera.Completion = camera.RunAsync(Dispatcher.CurrentDispatcher, modelPath);
            return camera;
        }

        public void Stop()
        {
            decision.TrySetResult(StandState.Unavailable);
            // An individual camera driver can take time to cancel startup.
            if (!Completion.IsCompleted)
                Task.Run(() => { try { stop.Cancel(); } catch (ObjectDisposedException) { } });
        }

        private async Task RunAsync(Dispatcher dispatcher, string modelPath)
        {
            StandState final = StandState.Unavailable;
            try
            {
                using (var startup = CancellationTokenSource.CreateLinkedTokenSource(stop.Token))
                {
                    startup.CancelAfter(TimeSpan.FromSeconds(10));
                    var loadModel = modelPath == null ? PoseModel.OpenEmbeddedAsync(startup.Token) :
                        PoseModel.OpenFileAsync(modelPath, startup.Token);
                    using (var model = await loadModel.ConfigureAwait(false))
                    {
                        MediaCapture capture = null;
                        try
                        {
                            // Windows requires the first call to InitializeAsync on the STA thread.
                            var initialize = await dispatcher.InvokeAsync(() =>
                            {
                                capture = new MediaCapture();
                                return capture.InitializeAsync(new MediaCaptureInitializationSettings
                                {
                                    StreamingCaptureMode = StreamingCaptureMode.Video,
                                    SharingMode = MediaCaptureSharingMode.SharedReadOnly,
                                    MemoryPreference = MediaCaptureMemoryPreference.Cpu
                                });
                            }, DispatcherPriority.Normal, startup.Token).Task.ConfigureAwait(false);
                            await WinRtTask.Run(initialize, startup.Token).ConfigureAwait(false);
                            var source = capture.FrameSources.Values
                                .Where(s => s.Info.SourceKind == MediaFrameSourceKind.Color)
                                .OrderByDescending(s => s.Info.MediaStreamType == MediaStreamType.VideoPreview)
                                .FirstOrDefault();
                            if (source == null) return;
                            final = await ReadPosesAsync(capture, source, model, startup.Token).ConfigureAwait(false);
                        }
                        finally { if (capture != null) capture.Dispose(); }
                    }
                }
            }
            catch (Exception error)
            {
                if (error is UnauthorizedAccessException || error.HResult == unchecked((int)0x80070005))
                    final = StandState.Blocked;
            }
            finally
            {
                // Terminal state is visible only after the frame reader and camera have closed.
                SetState(final);
                stop.Dispose();
            }
        }

        private async Task<StandState> ReadPosesAsync(MediaCapture capture, MediaFrameSource source,
            PoseModel model, CancellationToken startup)
        {
            var format = source.CurrentFormat.VideoFormat;
            double scale = Math.Min(1, 384.0 / Math.Max(1, Math.Max(format.Width, format.Height)));
            var size = new BitmapSize
            {
                Width = Math.Max(2U, 2 * (uint)Math.Round(format.Width * scale / 2)),
                Height = Math.Max(2U, 2 * (uint)Math.Round(format.Height * scale / 2))
            };

            using (var reader = await WinRtTask.Result(capture.CreateFrameReaderAsync(
                source, MediaEncodingSubtypes.Argb32, size), startup).ConfigureAwait(false))
            {
                reader.AcquisitionMode = MediaFrameReaderAcquisitionMode.Realtime;
                var onFrame = new Windows.Foundation.TypedEventHandler<MediaFrameReader, MediaFrameArrivedEventArgs>(
                    (sender, args) => CheckFrame(sender, model));
                reader.FrameArrived += onFrame;
                StandState outcome = StandState.Unavailable;
                try
                {
                    var status = await WinRtTask.Result(reader.StartAsync(), startup).ConfigureAwait(false);
                    if (status == MediaFrameReaderStartStatus.Success)
                    {
                        Interlocked.CompareExchange(ref state, (int)StandState.FrameBody, (int)StandState.Starting);
                        outcome = await WaitForDecisionAsync().ConfigureAwait(false);
                    }
                }
                catch (UnauthorizedAccessException) { outcome = StandState.Blocked; }
                catch (Exception) { }
                finally
                {
                    decision.TrySetResult(StandState.Unavailable);
                    reader.FrameArrived -= onFrame;
                }

                using (var cleanup = new CancellationTokenSource(TimeSpan.FromSeconds(2)))
                {
                    try { await WinRtTask.Run(reader.StopAsync(), cleanup.Token).ConfigureAwait(false); }
                    catch (Exception) { }
                }
                // An in-flight frame may still be evaluating. Let it finish before disposing the model.
                lock (frameLock) { }
                return outcome;
            }
        }

        private async Task<StandState> WaitForDecisionAsync()
        {
            using (var initialTimeout = CancellationTokenSource.CreateLinkedTokenSource(stop.Token))
            {
                Task timer = Task.Delay(TimeSpan.FromSeconds(35), initialTimeout.Token);
                Task completed = await Task.WhenAny(decision.Task, firstStand.Task, timer).ConfigureAwait(false);
                if (completed != timer || firstStand.Task.IsCompleted)
                {
                    initialTimeout.Cancel();
                    // In continuous mode the first rise starts the break. Only a stop or failure closes the reader.
                    return await decision.Task.ConfigureAwait(false);
                }
                return stop.IsCancellationRequested ? StandState.Unavailable : StandState.TimedOut;
            }
        }

        private void CheckFrame(MediaFrameReader reader, PoseModel model)
        {
            if (decision.Task.IsCompleted || !Monitor.TryEnter(frameLock)) return;
            try
            {
                long now = clock.ElapsedMilliseconds;
                if (decision.Task.IsCompleted || now - lastSample < sampleIntervalMs) return;
                lastSample = now;
                using (var frame = reader.TryAcquireLatestFrame())
                {
                    if (frame == null || frame.VideoMediaFrame == null) return;
                    using (var bitmap = frame.VideoMediaFrame.SoftwareBitmap)
                    {
                        if (bitmap == null) return;
                        float[] pose = EstimateBitmap(model, bitmap);
                        if (decision.Task.IsCompleted) return;
                        var result = observe(pose, now);
                        if (result == StandState.Confirmed && !trackSitting)
                            decision.TrySetResult(result);
                        else
                        {
                            SetState(result);
                            if (result == StandState.Confirmed) firstStand.TrySetResult(true);
                        }
                    }
                }
            }
            catch (Exception) { decision.TrySetResult(StandState.Unavailable); }
            finally { Monitor.Exit(frameLock); }
        }

        internal static float[] EstimateBitmap(PoseModel model, SoftwareBitmap bitmap)
        {
            if (bitmap.BitmapPixelFormat == BitmapPixelFormat.Bgra8) return CopyAndEstimate(model, bitmap);
            using (var converted = SoftwareBitmap.Convert(bitmap, BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore))
                return CopyAndEstimate(model, converted);
        }

        private static float[] CopyAndEstimate(PoseModel model, SoftwareBitmap bitmap)
        {
            int length = checked(bitmap.PixelWidth * bitmap.PixelHeight * 4);
            if (length > 16 * 1024 * 1024) throw new InvalidOperationException("Camera frame is too large.");
            var buffer = new Windows.Storage.Streams.Buffer((uint)length);
            bitmap.CopyToBuffer(buffer);
            if (buffer.Length != length) throw new InvalidOperationException("Incomplete camera image.");
            var pixels = new byte[length];
            try
            {
                using (var reader = DataReader.FromBuffer(buffer)) reader.ReadBytes(pixels);
                return model.Estimate(pixels, bitmap.PixelWidth, bitmap.PixelHeight);
            }
            finally { Array.Clear(pixels, 0, pixels.Length); }
        }

        private void SetState(StandState next) { Volatile.Write(ref state, (int)next); }
    }
}
