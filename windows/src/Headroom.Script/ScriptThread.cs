namespace Headroom.Script;

/// <summary>
/// Runs evaluations on a thread with a large stack: calls nest 256 deep and elements 64 deep in each, and the
/// interpreter recurses for both.
/// </summary>
internal static class ScriptThread
{
    private const int StackSize = 64 * 1024 * 1024;

    public static Task<T> RunAsync<T>(Func<T> body)
    {
        var completion = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                completion.SetResult(body());
            }
            catch (Exception ex)
            {
                completion.SetException(ex);
            }
        }, StackSize)
        {
            IsBackground = true,
            Name = "Headroom Script",
        };
        thread.Start();
        return completion.Task;
    }

    public static T Run<T>(Func<T> body) => RunAsync(body).GetAwaiter().GetResult();
}
