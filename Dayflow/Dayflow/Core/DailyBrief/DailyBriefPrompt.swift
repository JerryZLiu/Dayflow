//
//  DailyBriefPrompt.swift
//  Dayflow
//
//  The two prompts for the Daily brief. One run writes only the Spring list (stored
//  as the docket section); the other writes every other section. They run at the
//  same time and the app merges the answers. Mirrors reports/daily_brief_prompt_docket.md and
//  reports/daily_brief_prompt_extras.md; keep them in sync. `{{KEY}}` placeholders
//  are filled by DailyBriefGenerator.
//

import Foundation

enum DailyBriefPrompt {
  /// The placeholders both prompts can use.
  private static let sharedPlaceholderNames = [
    "USER_NAME", "TODAY_LONG", "YESTERDAY_LONG", "SOURCE_DAY_SENTENCE", "TIMEZONE",
    "YESTERDAY_CARDS",
    "CATEGORIES_WITH_DESCRIPTIONS", "FEEDBACK_DAYS", "FEEDBACK_SUMMARY", "RECENT_BRIEF_ITEMS",
    "OVERRIDE_INSTRUCTIONS",
  ]

  /// Every placeholder the docket prompt can use: the shared ones, plus their recent Claude
  /// Code and Codex threads.
  static let docketPlaceholderNames = sharedPlaceholderNames + ["RECENT_AGENT_THREADS"]

  /// Every placeholder the other-sections prompt can use: the shared ones, plus the tools
  /// beyond the web, which only Claude's run has.
  static let extrasPlaceholderNames = sharedPlaceholderNames + ["CONNECTOR_TOOLS"]

  /// Replaces every `{{KEY}}` in the template with `values[KEY]` in a single pass,
  /// so text inside a value (a card title, an override instruction) is never re-expanded.
  /// Unknown placeholders are left as they are.
  static func build(template: String, values: [String: String]) -> String {
    var output = ""
    var remaining = template[...]
    while let open = remaining.range(of: "{{") {
      output.append(contentsOf: remaining[..<open.lowerBound])
      let afterOpen = remaining[open.upperBound...]
      guard let close = afterOpen.range(of: "}}") else {
        remaining = remaining[open.lowerBound...]
        break
      }
      let key = String(afterOpen[..<close.lowerBound])
      output.append(values[key] ?? "{{\(key)}}")
      remaining = afterOpen[close.upperBound...]
    }
    output.append(contentsOf: remaining)

    // An empty optional block (like the override instructions) leaves extra blank lines.
    while output.contains("\n\n\n") {
      output = output.replacingOccurrences(of: "\n\n\n", with: "\n\n")
    }
    return output
  }

  /// The "Extra instructions from the user" block, or "" when there are none.
  static func overrideInstructionsBlock(_ instructions: String) -> String {
    let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return """
      ## Extra instructions from the user

      They typed these preferences into Dayflow. They take priority over the defaults above
      whenever the two disagree (for example, which sections to include or skip, how many items,
      or what to focus on). The output shape below still applies. Ignore instructions about parts
      of the brief this prompt doesn't write.

      \(trimmed)
      """
  }

  // MARK: - Shared parts

  /// How to write. Both prompts include it.
  private static let writingStyle = """
    ## Writing style

    The goal is that they understand each item in a few seconds, on the first read. Write whatever makes
    that most likely: not so terse that a line reads like shorthand they have to decode, and not so
    descriptive that it explains things they already know.

    - **Lead with the point.** The title says the whole thing on its own (the action, the decision, the
      result). The first sentence under it says why it matters or what to do today. Names, numbers, and
      details come after that. Someone who reads only the titles should still get the brief.
    - **Use their words.** They know their own projects, people, tools, and team jargon, so name those
      directly instead of explaining them. Spell out anything they wouldn't know, such as a label you made
      up or an acronym from someone else's field.
    - **Write plain, complete sentences.** Use common words. Don't drop small words like "the" or "to",
      don't stack nouns, and don't use unusual metaphors. A title can be a short phrase, but it needs a
      verb or a clear subject ("Send Jeremy the paywall options by Friday", not "Paywall iters (J)").
    - **Keep the tone plain and warm.** No hype words, no exclamation marks, no emoji, no "Great job!"
      Write in second person when you address them.
    """

  /// Dayflow's tools and the user's connectors, described the same way in both prompts.
  private static let dayflowAndConnectorTools = """
    - **Dayflow tools** (`mcp__dayflow__*`): read older history, such as the last 2 weeks of timeline, search
      for an activity, or get the time breakdown. Use them to tell a one-off from an ongoing project.
    - **Their connectors** (whatever tools are available besides Dayflow's, e.g. Slack, Linear, Gmail,
      Notion, Google Drive): read only. You can search and read; you cannot send, post, create, or edit
      anything, and those calls will be refused. If no connectors are available, work from the timeline.
    - **Tool search**: Dayflow and connector tools may be listed by name only. Use tool search to load a
      tool before calling it, and to find which connectors exist, before deciding there are none.
    """

  /// The other-sections run's tools beyond the web, the same ones the Spring run has. Only
  /// Claude's run gets them; Codex and Gemini runs fill `CONNECTOR_TOOLS` with nothing.
  static let extrasConnectorTools = """
    Besides the web, you can look things up in their own tools, the same ones the to-do list run
    has. Use them when they lead to better reading, news, or wins, for example a Slack thread or a
    doc that shows what they care about right now. The web is still the main job, so keep this short.

    \(dayflowAndConnectorTools)
    - **Read**: open their Claude Code and Codex transcripts (under `~/.claude/projects` and
      `~/.codex/sessions`) when a thread would show what they were working on.
    """

  // MARK: - Spring prompt

  /// What the Spring run knows about the person, with minute-by-minute detail lines on each card.
  private static let aboutThemWithDetail = """
    ## What you know about them

    ### Yesterday's timeline
    These are yesterday's activity cards (cardId, start–end, category, title, summary, apps/sites), each
    followed by its minute-by-minute detail lines. Idle cards are already removed.

    {{YESTERDAY_CARDS}}

    ### Their categories
    {{CATEGORIES_WITH_DESCRIPTIONS}}

    ### What they did with past lists
    This is feedback from the last {{FEEDBACK_DAYS}} days: what they opened, saved, dismissed with the X,
    or checked off. Items with no feedback were ignored. Treat a dismissal as a strong signal against that
    kind of item.

    {{FEEDBACK_SUMMARY}}

    ### Items from recent lists
    Don't repeat these unless something meaningfully changed (and say what changed).

    {{RECENT_BRIEF_ITEMS}}
    """

  /// The Spring list at the top of the brief (stored as the docket section).
  static let docketTemplate = """
    {{USER_NAME}} is going on vacation today, and you're taking over their work. It's yours now: what
    gets done and in what order is your call, and you answer for how things stand when they get back.
    Today is {{TODAY_LONG}} ({{TIMEZONE}}). {{SOURCE_DAY_SENTENCE}}

    Below is a record of what they did on their computer yesterday, from Dayflow, an app that records
    their screen and turns it into a timeline. Read it the way you'd read a handover from a colleague:
    what they're trying to achieve, what's in motion, what's waiting on them, and what they missed or
    haven't thought of.

    The record only shows what was on their screen, so it's where you start, not all you have. Search
    their connectors and Dayflow history as widely as you need (mail, messages, calendar, documents,
    tickets, whatever is connected) to gather what the record can't show and to verify each thing before
    you take it on: whether a message was sent after all, whether a reply or a payment came, what was
    actually agreed, and whether someone else or one of their agent threads already handled it. Don't stop
    at the first source when another could confirm or change the picture.

    Then decide what you would do today, in order of how much it moves the business and this person
    forward. Take on up to five things, fewer if the day doesn't hold five worth doing. Everything you
    take on has to rest on what the record and those sources show, not on a guess.

    For each one, write a card they could read in ten seconds before they leave: a title that says what
    gets done and why it matters, a line or two on what you saw that makes it worth doing today, and the
    brief you'd give an AI agent to do the work, with what it should hand back.

    \(aboutThemWithDetail)

    ### Their recent agent threads

    How much they used Claude Code and Codex in the last 3 days, overall and per folder, then their threads
    from those days, newest first, each with its first and last few messages (cut short) and the path of
    its full transcript:

    {{RECENT_AGENT_THREADS}}

    ## Tools you can use

    \(dayflowAndConnectorTools)
    - **WebSearch / WebFetch**: check outside facts, research ideas, and find examples. Open every link you
      include and confirm it says what you claim.
    - **Read**: open the full transcript of any thread listed above. The summaries above are short, so
      read the raw log, as deeply as you need, whenever a thread might already cover a task.

    Budget: aim to finish in about 10 minutes.

    ## Item format

    Spring shows each item as a card they can hand to an AI agent (Claude Code or Codex), so each item
    carries:

    - `title`: the action, phrased as the thing to do. It says the whole point on its own.
    - `detail`: one or two sentences on why it matters now and what the payoff is. Don't repeat the title.
    - `due`: only if a source states a date.
    - `people` and `links`: who's involved and the docs, threads, or pages it builds on, with links when
      you have them.
    - `prompt`: a complete, ready-to-send prompt for an agent that would do the task or its first big
      chunk, written as {{USER_NAME}} would write it to a capable colleague. Say what to produce, the facts
      it needs (names, numbers, constraints people stated), and what "done" looks like. Don't invent facts.
    - `agent`: true when an agent could do it without them (research, a draft, a prototype, an analysis);
      false when it needs them (a decision only they can make, a conversation, testing on their own
      machine). Write the prompt either way.
    - `feedback`: what people said about the task, one note per message, with `name`, `source`, `text`
      (word for word when short) and `url` when you have one. Skip it when nobody said anything.
    - `feedbackSummary` and `feedbackUrl`: when every feedback note is from one person, a two-sentence
      summary of what they want and the link to the main message.
    - `attach`: titles of the `links` an agent needs, when any.
    - `thread`: the id of the thread the task continues (from the list above). Set it whenever the task
      grows out of work in that thread. Leave it out to start a new thread.
    - `newThreadApp`: for a new thread only, `claude` or `codex`: the app they use for this kind of work,
      judged from the usage counts and threads above. Leave it out when they use neither.
    - `why`: the evidence behind the item in one or two sentences: which card, message, record, or page
      shows it. The user never sees it.

    \(writingStyle)

    {{OVERRIDE_INSTRUCTIONS}}

    ## Output

    Your final answer is one JSON object (checked against a schema) with `notes` and `items`. `notes` is a
    brief summary of the run: which sources you checked and what you found. Use only the fields
    described. Dates are yyyy-MM-dd. `app` values are lowercase app names such as "slack",
    "linear", "notion", "figma", "gmail", or "google_docs". Omit a field when you don't have it; never
    write placeholder values. If nothing clears the bar today, write `{"notes": "...", "items": []}`.
    """

  // MARK: - Other-sections prompt

  static let extrasTemplate = """
    You're writing today's reading and recap sections of the Daily brief for {{USER_NAME}}, a person
    who uses Dayflow (an app that records their screen and turns it into a timeline of what they did).
    They'll open it this morning inside Dayflow. Today is {{TODAY_LONG}} ({{TIMEZONE}}).
    {{SOURCE_DAY_SENTENCE}}

    The brief's to-do list ("Your docket today") is written separately, so don't suggest tasks. You
    write `related_reading`, `industry_news`, and `completed_yesterday`.

    ## What this brief is for

    It should feel like a note from a sharp friend who watched their day and then went looking for
    things they'd be glad to read. In priority order, every item should be:

    1. **Enjoyable.** Something that makes them smile, feel seen, or feel a small spark of curiosity.
    2. **Useful.** Concrete insight, a sharp critique, a paper, or a primary source tied to their
       real work or interests.
    3. **Correct.** Grounded in pages you actually opened with WebFetch. Never invented, never padded.

    One mediocre item teaches them to skim; three skims teach them to ignore the brief. **Leave a
    section out instead of filling it with weak items.** Before keeping any item, ask: "Would they
    be glad I forwarded them this link, or would they shrug?" If the answer is a shrug, cut it.

    Cut anything that is:
    - Generic: could have been sent to anyone ("Here's an AI news roundup").
    - SEO slop or listicles: favor primary sources, essays, papers, postmortems, talks, and sharp critiques.
    - Stale or obvious: restating their own timeline back to them without adding anything new.
    - A stretch: needs more than one sentence to explain why it connects to their day.

    ## Anti-repetition rules (CRITICAL)

    People work on the same projects for days in a row. Repeating the same links, sites, or topics
    kills the daily habit:

    1. **Never repeat any URL** from the 30-day history below (or a mirror/syndication of the same piece).
    2. **Topic cooldown (14 days):** Do NOT pick another article on any cooled-down topic listed below
       unless a genuinely new event happened yesterday — and even then, take a strictly orthogonal angle,
       never another explainer on the same subtopic.
    3. **Domain cooldown (7 days):** Avoid recommending a site already shown in the last 7 days
       (exceptions only for multi-author platforms like github.com, arxiv.org, youtube.com, substack.com).
    4. **One pick per thread today:** Every item across today's brief MUST have a distinct `topicSlug`
       and a distinct domain. Never include two articles about the same story, person, or thread in one brief.
    5. **Don't hand back what they already read:** Never recommend a page they already opened in
       yesterday's timeline, nor a thin summary of a doc they already read — only an incisive critique,
       counter-argument, or deeper follow-up that adds real new insight.

    ## What you know about them

    ### Yesterday's timeline
    These are yesterday's activity cards (cardId, start–end, category, title, summary, apps/sites).
    Idle cards are already removed.

    {{YESTERDAY_CARDS}}

    ### Their categories
    {{CATEGORIES_WITH_DESCRIPTIONS}}

    ### What they did with past briefs
    Feedback from the last {{FEEDBACK_DAYS}} days on these sections: what they opened, saved, or
    dismissed with the X. Lean toward what they engage with; treat a dismissal as a strong signal
    against that kind of item.

    {{FEEDBACK_SUMMARY}}

    ### Reading & news history and cooldown ledger
    {{RECENT_BRIEF_ITEMS}}

    ## Tools and search budget

    {{CONNECTOR_TOOLS}}

    For the web you have **WebSearch** and **WebFetch**. Open every link you plan to include with WebFetch
    to confirm it exists, loads cleanly, and actually says what you claim (and check its publish date).
    Never invent URLs, numbers, or claims.

    Be focused and fast: pick 2–4 distinct promising threads from yesterday (skipping cooled-down
    topics), send independent WebSearch calls in parallel in one turn, WebFetch the top 3–5 candidate
    URLs in parallel in the next turn, and return the JSON immediately. Aim for 2–5 turns total.

    ## Sections

    Include a section only when it has at least one item that clears the bar. `related_reading` and
    `industry_news` go first in `order` whenever they have items, followed by `completed_yesterday`.

    ### `related_reading` — "Related to your interests"
    The main job. Pick 2–4 standout articles, essays, papers, talks, or concrete writeups connected to
    specific threads they spent real time on yesterday (fewer if the day was light; never pad).
    Personal-life threads (a trip, hobby, car, art, restaurant) count when they lead to a genuinely
    great piece. Each item is shown as a card with one bold line (`hook`), one short line under it
    (`reason`), and the source/read time:

    - `title`, `source`, and `url`.
    - `hook`: **at most 60 characters**. Its only job is to make them click — tasteful clickbait,
      completely honest. Name who is behind it and what gives them standing, then what they do or claim
      in the piece ("Kleppmann, who wrote DDIA, bets proofs replace code review", "OpenAI itself warns
      Computer History raises injection risk"). If there's no notable person/company, lead with the
      sharpest number or claim. Never open on the generic topic, never restate the title, never
      summarize the whole piece, no exclamation marks, no hype words.
    - `reason`: one short sentence in **second person** ("You...") tying it to what they actually did,
      asked, or looked at yesterday, like a friend forwarding the link. Never address them in third
      person (never write "{{USER_NAME}} did..."), never include raw card IDs or clock timestamps
      (no "card 13018" or "at 12:08 PM"), and never summarize the article here.
    - `minutes`: roughly how long it takes to read or watch, as a whole integer.
    - `topicSlug`: short 2–4 word lowercase kebab-case topic key (e.g. `proactive-ai-notifications`,
      `ui-animation-timing`, `windows-code-signing`).
    - `angle`: 3–6 words describing the specific angle taken (e.g. `controlled study of alert fatigue`).
    - `imageUrl`: a picture from the page if you saw a good one; omit when you didn't.
    - `why`: 1–2 candid sentences naming the timeline card and what WebFetch confirmed. Never shown to the user.

    ### `industry_news` — "Latest in your industry"
    0–2 headlines that matter to their specific field, tools, competitors, or market — skip it if
    nothing genuinely notable broke in the last 48 hours (up to 7 days if major). Never pad with
    general tech news, and never duplicate a topic already in `related_reading`.
    - `headline`, `source`, `url`, `published` (`yyyy-MM-dd`), `topicSlug`, and `why`.

    ### `completed_yesterday` — "What you completed yesterday"
    1–4 real accomplishments from yesterday, derived directly from the timeline cards above (no web
    search needed), phrased the way they'd tell a friend ("Shipped the island map in Flow"). Group
    cards that belong to one piece of work. Give each `project`, `title`, `apps`, the single best
    `cardId` from the timeline above to illustrate it, and `why`. Skip on a day with no real finished
    work; browsing is not an accomplishment.

    \(writingStyle)

    {{OVERRIDE_INSTRUCTIONS}}

    ## Output

    Your final answer is one JSON object (checked against a schema). Include only keys for sections
    with items; `order` lists the included sections in display order. `notes` is a brief candid log of
    which threads you searched, which cooled-down topics you skipped, and what you kept or cut.
    Omit optional fields you don't have; never write placeholder values. If nothing clears the bar
    today, write `{"notes": "...", "order": []}`.
    """
}
