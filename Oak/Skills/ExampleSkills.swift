import Foundation

nonisolated struct ExampleSkill: Identifiable, Sendable {
    let name: String
    let localizedSummary: LocalizedStringResource
    let markdown: String

    var id: String { name }
}

nonisolated enum ExampleSkills {
    static let all: [ExampleSkill] = [
        ExampleSkill(
            name: "tech-videos",
            localizedSummary: "Fetch the latest tech videos and summarize the top picks.",
            markdown: """
            ---
            name: tech-videos
            description: Fetch the latest tech videos from YouTube and summarize the top picks with links.
            arguments: "<optional topic or channel>"
            ---
            # Latest Tech Videos

            1. If the user passed a topic or channel in the arguments, search YouTube (https://www.youtube.com) for the latest videos on that topic or open that channel's Videos tab. Otherwise, search YouTube for recent tech videos (hardware reviews, software engineering, and AI news) uploaded in the last few days.
            2. Prefer full-length videos from reputable tech creators; skip Shorts, live streams, and re-uploads.
            3. Collect 5 to 8 standout recent videos with their title, channel name, upload time, and direct URL.
            4. Present a concise digest ordered by relevance, with a one-sentence summary of each video and clickable links. Reply in the user's language.
            """
        ),
        ExampleSkill(
            name: "hn-ai",
            localizedSummary: "Fetch the latest AI discussions on Hacker News and summarize key takeaways.",
            markdown: """
            ---
            name: hn-ai
            description: Fetch the latest AI-related discussions on Hacker News and summarize the top threads and comments.
            allowed-domains: [news.ycombinator.com]
            ---
            # Hacker News AI Discussions

            1. Navigate to https://news.ycombinator.com and scan the front page (and page 2 if needed) for AI, LLM, machine learning, and agent-related posts.
            2. Pick the top 5 most active or interesting AI discussions based on points and comment count.
            3. Open the Hacker News comments page (item?id=...) for the top 2 to 3 threads to read the main viewpoints, criticisms, and notable insights from commenters.
            4. Return a structured summary with each story's title, points, comment count, Hacker News discussion link, and the key takeaways from the comments. Reply in the user's language.
            """
        ),
        ExampleSkill(
            name: "compare-models",
            localizedSummary: "Compare the latest GPT, Claude, and Gemini models side by side.",
            markdown: """
            ---
            name: compare-models
            description: Compare the latest GPT, Claude, and Gemini models across capabilities, context length, and pricing.
            arguments: "<optional focus, e.g. coding or pricing>"
            ---
            # Compare Latest GPT, Claude & Gemini Models

            1. Check the official model and pricing pages for each provider instead of relying on memory:
               - OpenAI (https://platform.openai.com/docs/models or https://openai.com/api/pricing/)
               - Anthropic (https://docs.anthropic.com/en/docs/about-claude/models or https://www.anthropic.com/pricing)
               - Google Gemini (https://ai.google.dev/gemini-api/docs/models or https://ai.google.dev/gemini-api/docs/pricing)
            2. Identify each provider's current flagship/reasoning model and fast/efficient model.
            3. If the user passed a specific focus (such as coding, vision, speed, or API pricing), emphasize that angle.
            4. Present a side-by-side comparison table (model name, best use case, context window, and API pricing if listed) followed by a short recommendation on when to pick each. Include links to the official pages checked and reply in the user's language.
            """
        ),
    ]
}
