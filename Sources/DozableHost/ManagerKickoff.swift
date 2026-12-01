import Foundation

/// What a workspace's start says — pure (`ManagerLaunchTests`): the kick-off you post in the main room (the brief, then its
/// references), and START, the file a manager is told to read first. Neither ever holds a token: START names the
/// variable that names the token's file.
public enum ManagerKickoff {
    /// START's brief when the workspace was made with no description (782).
    public static let noDescription = "No description yet — ask in the room what to work on."

    /// Your first message in the main room: the brief as written, then its references.
    public static func briefPost(brief: String, refs: [String]) -> String {
        var s = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !refs.isEmpty {
            s += "\n\nReferences:\n" + refs.map { "- " + ($0.hasPrefix("/") ? DisplayPath.tilde($0) : $0) }.joined(separator: "\n")
        }
        return s
    }

    /// Your message when you edit the brief after the start: what changed is the whole new brief, so agents and you never
    /// disagree about what the work is.
    public static func briefEdited(brief: String, refs: [String]) -> String {
        "I edited the work:\n\n" + briefPost(brief: brief, refs: refs)
    }

    /// START: who it is and its room, how it talks (dozchat with `CHAT_TOKEN_FILE`), the skills by name, its instructions,
    /// what it can do in its isolation, what to do first, and the brief.
    /// `inbox`: it is reached by inbox (an unfenced Claude Code session) — what is said to it arrives in its session, and
    /// `dozchat receive` is refused for it, so START never tells it to poll.
    public static func startText(bot: String, workspace: String, room: String, isolation: ManagerIsolation, skills: [String],
                                 instructions: String?, brief: String, refs: [String], inbox: Bool = false,
                                 skillFiles: [String: String] = [:]) -> String {
        var s = "You are \(bot), the manager of the workspace \(workspace).\n"
        s += "Your room in chat: \(room)\n\n"
        s += "A workspace is an environment set up for getting work done: its agents, its rooms, the brief that says what the work is for, and any folders it works on (usually projects).\n\n"
        s += "## How you talk\n\n"
        s += "Use `dozchat` (on your PATH): `dozchat send \(room) \"…\"` to post, " + receiveText(inbox: inbox) + " "
        s += commandRule + " "
        s += roomManners + " "
        s += "To ask the person: `dozchat ask \(room) \"…\" --option yes=Yes --option no=No`, then `dozchat ask-show \(room) #N --wait 60` for the answer. "
        s += "Your token is in the file named by $\(ManagerLaunch.tokenFileVariable); never print it, never put it in a message or a file.\n\n"
        s += "## Skills\n\n"
        s += skillLines(AgentSkillFiles.manager, files: skillFiles, others: skills)
        if let i = instructions?.trimmingCharacters(in: .whitespacesAndNewlines), !i.isEmpty {
            s += "## Your instructions\n\n" + i + "\n\n"
        }
        s += "## What you can do\n\n"
        switch isolation {
        case .fenced, .vm:
            s += "You can talk in the room, but you cannot start or stop agents yet: ask the person in the room.\n\n"
        case .unfenced:
            s += "You act as the person: `doz` is on your PATH, and what you do is done as them.\n\n"
        }
        s += "## First\n\n"
        // 782: the description is optional — with none, the manager asks what to work on.
        if brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, refs.isEmpty {
            s += "Say in \(room) that you are up. Then ask the person what to work on, and wait for the answer.\n\n"
            s += "## The brief\n\n" + noDescription + "\n"
            return s
        }
        s += "Say in \(room) that you are up, and the brief in one line. Then wait for the person.\n\n"
        s += "## The brief\n\n" + briefPost(brief: brief, refs: refs) + "\n"
        return s
    }

    /// START's skills: each chat skill doz carries, to READ by its path (`skillFiles`: name → where this agent reads it —
    /// `AgentSkillFiles.paths`); one this install does not carry said plainly (the commands above are enough); then the
    /// bot's own skills by name.
    public static func skillLines(_ chat: [String], files: [String: String], others: [String]) -> String {
        var s = "Read each file below before anything else — it is a skill: how to take part in a room, and what the messages you see mean.\n"
        for n in chat {
            if let p = files[n] { s += "- \(n): read \(p)\n" }
            else { s += "- \(n): this install of doz does not carry its file — the dozchat commands above are what you need\n" }
        }
        for n in others { s += "- \(n)\n" }
        return s + "\n"
    }

    /// 795 (D-F4): how it runs dozchat. A Claude Code agent Dozable starts may run `Bash(dozchat:*)` — a plain dozchat command
    /// and nothing else — so a loop, a pipe, a chain or a substitution around it is refused; a manager that tried a `for`
    /// loop over its members' journals concluded "Bash is denied in this session" and stopped. One sentence in every START
    /// (a manager's, a worker's, a group manager's).
    public static let commandRule = "Run each dozchat command on its own, as one plain command — never in a loop, a pipe, an `&&` or `;` chain or `$(…)`: only a plain `dozchat …` command is allowed, so a compound one is refused. One refused command does not mean Bash is blocked: run it again as plain single dozchat commands, one at a time."

    /// 797 (D-F12): when a manager speaks in a room. A group manager reads every member's room, so it saw "bot2: what does
    /// index.html show?" and answered "I can't read town's index.html from here… ask bot2" beside bot2's own answer. One
    /// sentence in a workspace manager's START and a group manager's — never a worker's (a worker answers its manager).
    public static let roomManners = "In a room, answer only what is addressed to you, or what nobody else in the room can answer: a message that names another agent is theirs to answer. Never reply only to say you cannot do something or to send the person to someone else — say nothing instead."

    /// How what is said to it reaches it: it collects it with dozchat, or — reached by inbox — the chat server writes it
    /// into its session (`dozchat receive` is refused for an inbox participant: nothing is delivered twice).
    public static func receiveText(inbox: Bool) -> String {
        inbox
            ? "and what is said to you arrives in this session by itself, as a note from the chat server with the room, the sender and how to answer: you are reached by inbox, so you never collect messages yourself."
            : "`dozchat receive --wait 60 --ack` to collect what is said to you."
    }
}
