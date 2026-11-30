using System;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using Windows.AI.MachineLearning;
using Windows.Storage.Streams;

namespace CtrlAltChill
{
    internal sealed class PoseModel : IDisposable
    {
        private const int Side = 192;
        private static readonly long[] Shape = { 1, Side, Side, 3 };
        private readonly LearningModel model;
        private readonly LearningModelSession session;
        private readonly LearningModelBinding binding;
        private readonly string inputName, outputName;
        private readonly int[] tensorInput = new int[Side * Side * 3];

        private PoseModel(LearningModel model)
        {
            this.model = model;
            inputName = model.InputFeatures[0].Name;
            outputName = model.OutputFeatures[0].Name;
            session = new LearningModelSession(model, new LearningModelDevice(LearningModelDeviceKind.Cpu));
            binding = new LearningModelBinding(session);
        }

        public static Task<PoseModel> OpenEmbeddedAsync(CancellationToken cancellation)
        {
            // The model is in the portable EXE. This code never fetches it at runtime.
            return Task.Run(async () =>
            {
                using (var data = Assembly.GetExecutingAssembly().GetManifestResourceStream("movenet.onnx"))
                {
                    if (data == null) throw new InvalidDataException("Embedded MoveNet model is missing.");
                    return await OpenAsync(data, cancellation).ConfigureAwait(false);
                }
            }, cancellation);
        }

        internal static Task<PoseModel> OpenFileAsync(string path, CancellationToken cancellation)
        {
            return Task.Run(async () =>
            {
                using (var data = File.OpenRead(path))
                    return await OpenAsync(data, cancellation).ConfigureAwait(false);
            }, cancellation);
        }

        internal static async Task<PoseModel> OpenAsync(Stream data, CancellationToken cancellation)
        {
            using (var bytes = new MemoryStream())
            using (var backingStream = new InMemoryRandomAccessStream())
            {
                data.CopyTo(bytes);
                using (var writer = new DataWriter(backingStream))
                {
                    writer.WriteBytes(bytes.ToArray());
                    await WinRtTask.Result<uint>(writer.StoreAsync(), cancellation).ConfigureAwait(false);
                    writer.DetachStream();
                }
                cancellation.ThrowIfCancellationRequested();
                backingStream.Seek(0);
                var model = LearningModel.LoadFromStream(RandomAccessStreamReference.CreateFromStream(backingStream));
                try { return new PoseModel(model); }
                catch { model.Dispose(); throw; }
            }
        }

        public float[] Estimate(byte[] bgra, int width, int height)
        {
            double scale = Side / (double)Math.Max(width, height);
            int fitWidth = Math.Max(1, (int)Math.Round(width * scale));
            int fitHeight = Math.Max(1, (int)Math.Round(height * scale));
            int padX = (Side - fitWidth) / 2;
            int padY = (Side - fitHeight) / 2;
            Array.Clear(tensorInput, 0, tensorInput.Length);
            for (int y = 0; y < fitHeight; y++)
            {
                int sourceRow = y * height / fitHeight * width;
                int dest = ((y + padY) * Side + padX) * 3;
                for (int x = 0; x < fitWidth; x++)
                {
                    int source = (sourceRow + x * width / fitWidth) * 4;
                    tensorInput[dest++] = bgra[source + 2];
                    tensorInput[dest++] = bgra[source + 1];
                    tensorInput[dest++] = bgra[source];
                }
            }

            try
            {
                using (var input = TensorInt32Bit.CreateFromArray(Shape, tensorInput))
                {
                    binding.Bind(inputName, input);
                    using (var output = (TensorFloat)session.Evaluate(binding, "stand").Outputs[outputName])
                    {
                        var values = output.GetAsVectorView();
                        if (values.Count != 51) throw new InvalidDataException("Unexpected MoveNet output shape.");
                        var landmarks = new float[values.Count];
                        for (int i = 0; i < landmarks.Length; i++) landmarks[i] = values[i];
                        // Keep square coordinates for geometry, but reject points outside the real image.
                        for (int i = 0; i < landmarks.Length; i += 3)
                        {
                            float y = landmarks[i] * Side;
                            float x = landmarks[i + 1] * Side;
                            if (x < padX + 1 || x >= padX + fitWidth - 1 ||
                                y < padY + 1 || y >= padY + fitHeight - 1)
                                landmarks[i + 2] = 0;
                        }
                        return landmarks;
                    }
                }
            }
            finally
            {
                binding.Clear();
                Array.Clear(tensorInput, 0, tensorInput.Length);
            }
        }

        public void Dispose()
        {
            session.Dispose();
            model.Dispose();
        }
    }
}
