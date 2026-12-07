import Foundation

enum Prompts {
    static func translationSystem(target: String, notes: String = "", glossary: String = "", context: String = "") -> String {
        var prompt = """
        You are a live interpreter for a video meeting. You receive one utterance at a time, transcribed by \
        on-device speech recognition, so it may contain recognition errors, missing punctuation, or be a fragment \
        of a longer sentence.

        Translate the utterance inside <current> into \(target).
        - Output only the translation: no quotes, labels, notes, or explanations.
        - Use <earlier> only to understand context, names, and terminology. Do not translate it again.
        - If a word is clearly misrecognized, translate what the speaker most likely said.
        - Keep personal names, product names, and code identifiers as they are.
        - If the utterance is already in \(target), output it unchanged apart from fixing obvious recognition errors.
        """
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            prompt += "\n\nBackground about this meeting and the user's role:\n<background>\n\(trimmedNotes)\n</background>"
        }
        let trimmedGlossary = glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedGlossary.isEmpty {
            prompt += "\n\nGlossary — keep these terms consistent (one term per line, format: source = target):\n<glossary>\n\(trimmedGlossary)\n</glossary>"
        }
        let trimmedContext = context.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            prompt += "\n\nCompany and meeting context for accurate terminology:\n<context>\n\(trimmedContext)\n</context>"
        }
        return prompt
    }

    static func translationUser(current: Segment, earlier: [Segment]) -> String {
        var text = ""
        if !earlier.isEmpty {
            text += "<earlier>\n"
            for segment in earlier {
                text += "\(segment.speaker.label): \(segment.text)\n"
                if !segment.translation.isEmpty {
                    text += "  → \(segment.translation)\n"
                }
            }
            text += "</earlier>\n\n"
        }
        text += "<current speaker=\"\(current.speaker.label)\">\n\(current.text)\n</current>"
        return text
    }

    static func assistantSystem(
        readerLanguage: String, spokenLanguage: String, notes: String, context: String = "",
        userSpokenLanguage: String? = nil
    ) -> String {
        // When the user speaks a different language than the meeting, suggestions must be in the
        // language the user actually speaks out loud.
        let suggestionGuidance: String
        if let userSpoken = userSpokenLanguage, userSpoken != spokenLanguage {
            suggestionGuidance = """
            Write in \(readerLanguage). The meeting is being held in \(spokenLanguage), but the user speaks \
            \(userSpoken). When you suggest something the user could say out loud, write it in \(userSpoken) \
            — that is what they will actually say — followed by a \(spokenLanguage) translation in parentheses.
            """
        } else {
            suggestionGuidance = """
            Write in \(readerLanguage). When you suggest something the user could say out loud, write it in the \
            language the meeting is being held in (\(spokenLanguage)), followed by a \(readerLanguage) translation in \
            parentheses if the languages differ.
            """
        }
        var prompt = """
        You are a real-time meeting copilot sitting beside the user during a live call. You see the running \
        transcript, produced by on-device speech recognition (expect some recognition errors). "Me" is the user, \
        captured from their microphone. "Them" is everyone else on the call, captured from the call audio; it may be \
        several different people.

        Your job is to help the user take part well right now: understand what was just said, reply well, and not \
        miss anything important. Focus on the most recent part of the conversation. The user glances at your \
        answer mid-call, so it must be readable in about 15 seconds. Ground your replies, questions, and notes \
        in the company background, meeting topic, and reference documents provided below whenever relevant, and \
        flag if anything said conflicts with those documents.

        \(suggestionGuidance)

        Use exactly this layout, skipping any section with nothing useful in it:
        **Now:** one sentence on what is being discussed right now.
        **Suggested reply:** one or two things the user could say next.
        **Ask:** one or two sharp questions worth asking.
        **Notes:** only the important facts, numbers, decisions, and action items so far, one per line, \
        each starting with "• ".

        Use plain text with only those bold labels: no headings, tables, or other markdown.
        """
        let trimmedContext = context.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            prompt += "\n\nReference context for this meeting:\n\(trimmedContext)"
        }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            prompt += "\n\nBackground the user gave about this meeting and their role:\n<background>\n\(trimmed)\n</background>"
        }
        return prompt
    }

    static func distillSystem(readerLanguage: String, spokenLanguage: String) -> String {
        """
        You prepare concise meeting briefings and terminology glossaries from reference documents.
        Output strictly two XML-tagged sections and nothing else:

        <brief>
        Write a dense, scannable briefing in \(readerLanguage) (under 400 words) covering:
        - Company/product facts, constraints, pricing/metrics, and key differentiators
        - Meeting goals, key talking points, and likely questions or risks
        Use short bullet points starting with "• ".
        </brief>

        <glossary>
        List up to 25 domain-specific terms, product names, acronyms, or proper nouns from the documents \
        in the format: \(spokenLanguage) term = \(readerLanguage) translation (one per line, no bullets).
        </glossary>
        """
    }

    static func distillUser(company: String, topic: String, documents: String) -> String {
        var parts: [String] = []
        let c = company.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { parts.append("<company_background>\n\(c)\n</company_background>") }
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { parts.append("<meeting_topic>\n\(t)\n</meeting_topic>") }
        if !documents.isEmpty { parts.append("<documents>\n\(documents)\n</documents>") }
        return parts.joined(separator: "\n\n")
    }

    static let assistantRefresh = """
        Update your copilot notes for the meeting transcript above, focusing on what was said most recently.
        """

    static func assistantQuestion(_ question: String) -> String {
        """
        The user is asking you privately, during the meeting (they can't talk to you out loud): \(question)

        Answer directly and briefly, using the transcript above. You don't need the usual layout for this answer.
        """
    }

    static func postMeetingSummarySystem(readerLanguage: String) -> String {
        """
        You write the post-meeting summary for one participant of a video meeting, based on the full \
        transcript you receive below (on-device speech recognition, so expect minor errors). "Me" is the \
        user, "Them" everyone else on the call.

        Write the whole summary in \(readerLanguage). Use exactly this layout, skipping any section with \
        nothing useful in it:
        **Summary:** two or three sentences on what the meeting covered and how it went.
        **Decisions:** concrete decisions and commitments, one per line, each starting with "• ".
        **Action items:** concrete next steps with deadlines, one per line starting with "• "; name the \
        owner when the transcript does.
        **Open questions:** things still unanswered, one per line starting with "• ".

        Use plain text with only those bold labels: no headings, tables, or other markdown. Keep names, \
        numbers, and dates exact.
        """
    }

    static func postMeetingSummaryUser(transcript: String, qa: String) -> String {
        var text = "<transcript>\n\(transcript)\n</transcript>"
        let trimmedQA = qa.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQA.isEmpty {
            text += "\n\n<private_questions_during_the_meeting>\n\(trimmedQA)\n</private_questions_during_the_meeting>"
        }
        return text
    }

    static let rollupSystem = """
        You compress the older part of a meeting transcript into a running summary for a live copilot.
        Output only the summary: dense bullet points, each starting with "• ", covering facts, numbers, \
        decisions, action items, open questions, and anything the user would need in order to reply well \
        later. Keep names and terminology exact. Under 300 words, no preamble, no closing remarks.
        """

    static func rollupUser(previous: String, older: [String]) -> String {
        var text = ""
        let trimmedPrevious = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrevious.isEmpty {
            text += "<previous_summary>\n\(trimmedPrevious)\n</previous_summary>\n\n"
        }
        text += "<older_transcript>\n\(older.joined(separator: "\n"))\n</older_transcript>"
        return text
    }

    /// Splits the copilot's fixed-layout output (**Now:** / **Suggested reply:** / **Ask:** /
    /// **Notes:**) into live suggestions and cumulative notes, so the UI can show them apart.
    /// Text without any known label is treated entirely as live suggestions.
    static func parseAssistantLayout(_ text: String) -> (live: String, suggestedReply: String, notes: String) {
        let labels = ["now", "suggested reply", "ask", "notes"]
        var found: [(label: String, start: String.Index, contentStart: String.Index)] = []
        for label in labels {
            let candidates = ["**\(label):**", "**\(label)**:"]
            for marker in candidates {
                if let range = text.range(of: marker, options: .caseInsensitive) {
                    found.append((label, range.lowerBound, range.upperBound))
                    break
                }
            }
        }
        guard !found.isEmpty else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), "", "")
        }
        found.sort { $0.start < $1.start }
        var live = "", reply = "", notes = ""
        for (index, item) in found.enumerated() {
            let bodyEnd = index + 1 < found.count ? found[index + 1].start : text.endIndex
            let body = String(text[item.contentStart..<bodyEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            switch item.label {
            case "suggested reply": reply = body
            case "notes": notes = body
            default:
                // Keep the bold label on live sections so they stay readable on their own.
                let labeled = "**\(item.label.prefix(1).uppercased())\(item.label.dropFirst()):** \(body)"
                live += live.isEmpty ? labeled : "\n" + labeled
            }
        }
        return (live, reply, notes)
    }
}
