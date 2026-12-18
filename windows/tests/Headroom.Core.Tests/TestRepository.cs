namespace Headroom.Core.Tests;

/// <summary>The repository the tests run in, for the files shared by every frontend (lang/, core/).</summary>
internal static class TestRepository
{
    public static readonly string Root = Find();

    private static string Find()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
        {
            if (Directory.Exists(Path.Combine(directory.FullName, "lang", "conformance")))
            {
                return directory.FullName;
            }
        }

        throw new DirectoryNotFoundException("The repository root (with lang/conformance) was not found.");
    }
}
