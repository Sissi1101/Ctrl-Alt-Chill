using System;
using System.Threading;
using System.Threading.Tasks;
using Windows.Foundation;

namespace CtrlAltChill
{
    internal static class WinRtTask
    {
        public static async Task<T> Result<T>(IAsyncOperation<T> operation, CancellationToken cancellation)
        {
            var completion = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
            operation.Completed = (sender, status) =>
            {
                try { completion.TrySetResult(sender.GetResults()); }
                catch (Exception error) { completion.TrySetException(error); }
            };

            using (cancellation.Register(() => Cancel(operation)))
            {
                try { return await completion.Task.ConfigureAwait(false); }
                finally { Close(operation); }
            }
        }

        public static async Task Run(IAsyncAction action, CancellationToken cancellation)
        {
            var completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            action.Completed = (sender, status) =>
            {
                try { sender.GetResults(); completion.TrySetResult(true); }
                catch (Exception error) { completion.TrySetException(error); }
            };

            using (cancellation.Register(() => Cancel(action)))
            {
                try { await completion.Task.ConfigureAwait(false); }
                finally { Close(action); }
            }
        }

        private static void Cancel(IAsyncInfo operation)
        {
            try { operation.Cancel(); } catch (Exception) { }
        }

        private static void Close(IAsyncInfo operation)
        {
            try { operation.Close(); } catch (Exception) { }
        }
    }
}
