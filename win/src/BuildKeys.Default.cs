namespace Mark
{
    /// <summary>
    /// Empty defaults. At build time the keys are supplied as MSBuild properties
    /// (-p:MarkGeminiKey=...) from the environment or from repository secrets, and this
    /// file is swapped for a generated one. Keys are never committed to the repository.
    /// </summary>
    public static class BuildKeys
    {
        public const string Gemini = "";
        public const string Nvidia1 = "";
        public const string Nvidia2 = "";
        public const string Github = "";
    }
}
