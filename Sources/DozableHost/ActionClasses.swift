import Foundation

/// What an agent's request needs, by its HostOp — pure. EVERY operation is classified (the switch has no default, so a new
/// HostOp does not compile until it is): either the permissions it needs and the workspace it acts in, or Dozable's own —
/// never for an agent (an account, a key, a token, a terminal, the daemon, the settings, the ceilings themselves, anything
/// not in the table). Several needs: the strictest answer wins (a worker added unfenced needs `worker.start` and
/// `isolation.unfenced`). Only an agent's request is ever classified: the owner is never gated (`PermissionGate`).
/// docs/engineering/workspaces.md, "Permissions".
public enum ActionClass: Equatable, Sendable {
    /// Dozable's own: never for an agent, whatever it is granted.
    case dozableOwn
    /// These permissions (never empty), in this place.
    case needs([String], ActionTarget)
}

/// Where an action is: a workspace by name, a place (a sandbox or a session on this Mac) by its membership key, a chat room,
/// or nowhere in particular (outside every workspace).
public enum ActionTarget: Equatable, Sendable {
    case workspace(String?)
    case place(String?)
    case room(String?)
    case nowhere
}

public enum ActionClasses {
    /// The place a request names: `sandbox:NAME`, or `mac:SESSION` for `@mac`.
    static func place(_ r: HostRequest) -> ActionTarget {
        guard let n = r.name else { return .place(nil) }
        if MacPlace.isPlace(n) { return .place(r.session.map { "mac:" + $0 }) }
        return .place("sandbox:" + n)
    }

    /// The folder permissions a list of folders needs, by mode.
    static func folders(_ fs: [WorkspaceFolder]) -> [String] {
        var out: [String] = []
        if fs.contains(where: { $0.mode == "ro" }) { out.append("folder.read") }
        if fs.contains(where: { $0.mode != "ro" }) { out.append("folder.write") }
        return out
    }

    static func needs(_ perms: [String], _ t: ActionTarget) -> ActionClass {
        var seen: [String] = []
        for p in perms where !seen.contains(p) { seen.append(p) }
        return seen.isEmpty ? .dozableOwn : .needs(seen, t)
    }

    public static func classify(_ r: HostRequest) -> ActionClass {
        let w = r.workspaceRequest
        let ws = ActionTarget.workspace(w?.name)
        switch r.op {
        // workspace.read — its workspace, and the screens of its own agents
        case .workspaceShow, .workspaceLog, .workspaceReach, .workspaceFolders, .workspaceRuns, .workspaceRunChat, .workspaceDoc, .workspaceProposals:
            return needs(["workspace.read"], ws)
        case .workerList:
            return needs(["workspace.read"], .workspace(r.workerRequest?.workspace))
        case .permissionsShow, .permissionsWhy:
            return needs(["workspace.read"], .workspace(r.permissionsRequest?.workspace ?? r.permissionsRequest?.room?.split(separator: "/").first.map(String.init)))
        case .sessionScreen:
            return needs(["workspace.read"], place(r))
        // agent.start / agent.stop
        case .workspaceStart:
            return needs(["agent.start"], ws)
        case .workspaceStop:
            return needs(["agent.stop"], ws)
        // 791m: an agent's health on this Mac — restart (resume a chosen conversation), end, keep or unkeep, and find its
        // conversations — is `agent.health` in its workspace (a manager over its helpers; on a workspace or a group).
        case .sessionRestart where MacPlace.isPlace(r.name), .sessionEnd where MacPlace.isPlace(r.name),
             .sessionKeep where MacPlace.isPlace(r.name), .sessionFindConversation,
             // 792: answering the question an agent's Claude screen shows (trust, bypass, its security notes).
             .sessionAnswer:
            return needs(["agent.health"], place(r))
        case .start, .wake, .resume, .sessionResume, .sessionRestart, .sessionFg:
            return needs(["agent.start"], place(r))
        case .pause, .sleep, .hibernate, .shutdown, .sessionEnd:
            return needs(["agent.stop"], place(r))
        case .openSession:
            var p = ["agent.start"]
            if MacPlace.isPlace(r.name) {
                if let f = r.macFence {
                    if !(f.read ?? []).isEmpty { p.append("folder.read") }
                    if !(f.write ?? []).isEmpty { p.append("folder.write") }
                } else {
                    p.append("isolation.unfenced")
                }
            }
            if !(r.secrets ?? []).isEmpty { p.append("secret.use") }
            return needs(p, place(r))
        // workers
        case .workerAdd:
            var p = ["worker.start"]
            if r.workerRequest?.isolation == "unfenced" { p.append("isolation.unfenced") }
            if !(r.secrets ?? []).isEmpty { p.append("secret.use") }
            return needs(p, .workspace(r.workerRequest?.workspace))
        case .workerEnd:
            return needs(["worker.stop"], .workspace(r.workerRequest?.workspace))
        // a workspace made or edited: its room, its folders, an unfenced manager
        case .workspaceNew:
            var p = ["room.manage"]
            if w?.managerIsolation == "unfenced" { p.append("isolation.unfenced") }
            p += folders(w?.folders ?? [])
            return needs(p, ws)
        case .workspaceEdit:
            var p: [String] = []
            if w?.managerIsolation == "unfenced" { p.append("isolation.unfenced") }
            p += folders((w?.folders ?? []) + (w?.addFolders ?? []))
            // 790a: keeping an agent running is starting it again whenever it dies.
            if !(w?.keepAgents ?? []).isEmpty { p.append("agent.start") }
            // 803: its No-fence workers bypassing their permissions is starting agents that act as you (rule 2 is the
            // daemon's too, `ActingFor.workerBypassRefusal`); turning it off narrows what its workers may — a worker change.
            if w?.workerBypass == true { p.append("isolation.unfenced") }
            if w?.workerBypass == false { p.append("worker.stop") }
            return needs(p, ws)
        // the network
        case .netPolicy, .portOpen, .ports:
            return needs(["net.allow"], place(r))
        // your Keychain
        case .accountUse:
            return needs(["keychain.use"], place(r))
        case .accessGithubKey:
            return needs(["keychain.use"], .nowhere)
        // folders and files
        case .filesMkdir, .filesNew, .filesMove:
            return needs(["folder.write"], place(r))
        case .filesRm, .pointRm, .rm:
            return needs(["delete"], place(r))
        case .imageRm:
            return needs(["delete"], .nowhere)
        // rooms
        case .chatRoomArchive, .chatRoomRm:
            return needs(["room.manage"], .room(r.chatRoom?.room))
        case .chatAdd, .chatRemove, .chatSet:
            return needs(["room.manage"], .nowhere)
        // asks: the gate's answer first; allowed, the daemon still never speaks for an agent (`HostCore+ChatAsks`)
        case .chatAsk, .chatWithdraw:
            return needs(["chat.post"], .room(r.chatAsk?.room))
        case .chatDecide:
            return needs(["chat.decide"], .room(r.chatAsk?.room))
        case .chatAsks:
            return needs(["chat.read"], .nowhere)
        // the lifecycle
        case .workspaceSleep, .workspaceWake:
            return needs(["workspace.sleep"], ws)
        // runs (765): opened (reopen is run's old name) and finished — off for an agent until granted
        case .workspaceRun, .workspaceReopen:
            return needs(["run.open"], ws)
        case .workspaceFinish:
            return needs(["run.finish"], ws)
        // the work description (766): propose, decide, edit — each off for an agent until granted
        case .workspaceRetro:
            return needs(["description.propose"], ws)
        case .workspaceDecide:
            return needs(["description.decide"], ws)
        case .workspaceAddendum:
            return needs(["description.edit"], ws)
        // the run journal (767): reading, following and waiting need journal.read (on by default in the agent's own
        // workspace); an entry needs journal.write or journal.write:KIND, and evidence.attach to attach. Correcting another's
        // entry also needs journal.supersede — decided by the daemon once it has read whose the entry is.
        case .workspaceJournal, .workspaceJournalFollow:
            return needs(["journal.read"], ws)
        case .workspaceJournalAdd:
            let j = w?.journal
            var p = [j?.kind.flatMap { JournalKinds.isValid($0) ? "journal.write:" + $0 : nil } ?? "journal.write"]
            if !(j?.attach ?? []).isEmpty || !(j?.attachRef ?? []).isEmpty { p.append("evidence.attach") }
            return needs(p, ws)
        case .workspaceArchive, .workspaceRestore, .workspaceRunArchive:
            return needs(["workspace.archive"], ws)
        case .workspaceDelete:
            return needs(["workspace.delete"], ws)
        // Agents / Bots
        case .botNew, .botSet, .botRetire, .botAdopt:
            return needs(["bot.manage"], .nowhere)
        // 791m: an agent's health — reading it is `workspace.read` (or `agent.health`) in its workspace.
        case .agentStatus:
            return needs(["workspace.read"], .workspace(r.statusQuery?.workspace))
        // passing grants on
        case .permissionsGrant, .permissionsRevoke:
            let p = r.permissionsRequest
            return needs(["grant.give"], .workspace(p?.workspace ?? p?.room?.split(separator: "/").first.map(String.init)))
        // Dozable's own: never for an agent.
        case .ping, .create, .reset, .ls, .inspect, .sessions, .attach, .exec,
             .pointTake, .pointList, .pointRevert, .pointFork, .pointSaveImage, .imageList, .imageBake,
             .netLog, .netPermissions, .keySet, .keyRm, .keyList, .keyPolicy,
             .accountList, .accountAdd, .accountRemove, .accountDefault, .accountVerify, .accountRefresh, .accountEdit, .accountKeepalive,
             .events, .hostStop, .console, .imageTree, .templateCreate, .duplicate, .prepare, .prepareStatus, .prepareCancel, .onboard,
             .agentPrompt, .terminalLayout, .terminalLayoutSet, .bootLog, .buildLog, .resources, .resourcesRemove, .resourcesClean,
             .resourcesKernel, .bases, .builderStatus, .builderStart, .builderInstall, .sandboxSettings, .access, .tools, .toolsApply,
             .workspaceRules, .sessionForget, .sessionSend, .sessionLive, .sessionWait, .sessionQuarantine, .sessionBridges,
             .sessionTranscripts, .sessionKeep, .consentGive, .consentRevoke, .consentList, .doneForYou, .daemonHandover, .needsYouDismiss,
             .serviceAdd, .serviceList, .serviceStart, .serviceStop, .servicePause, .serviceRemove,
             .scheduleAdd, .scheduleList, .scheduleEdit, .schedulePause, .scheduleResume, .scheduleRemove, .scheduleRunNow, .plan, .copy, .plans, .models, .filesList, .filesOpen, .editors, .filesTree, .filesTreeSet, .rename,
             .sessionGrids, .dotfiles, .dotfilesResolve, .dotfilesUpdate,
             // 859: a look is a watch attach's (a person at the session); the summary reads every place's status.
             .sessionLooked, .attention,
             // 883: the sessions' status pushed — the owner's (read-only, like `sessions`).
             .sessionsWatch,
             .chatSync, .chatToken, .chatMembers, .chatWebhookSet, .chatWebhookRemove, .chatWebhookStatus, .chatImport,
             .workspaceList, .workspaceAdopt, .workspaceRelease, .workspaceRename, .workspacePlan, .workspaceLifecyclePlan,
             .chatRoomPlan, .botList, .botShow, .botToken, .workerPlan, .workerReset, .workspaceUpPlan, .workspaceUp, .workspaceDownPlan, .workspaceDown, .chatRoomClose, .chatRoomOpen, .macsList, .permissionsCeiling,
             .workspaceState, .workspaceSpace, .workspaceSpaceSave, .workspaceRunFrames,
             // FEEDS: the routes and the test door are the owner's.
             .workspaceFeeds, .workspaceFeedsEmit,
             .timelineCatalog, .timelineQuery, .timelineSubscribe, .timelineRetention, .timelineRebuild,
             // 771: the chat server's relay is the daemon's own path: an agent reaches it only with its chat token.
             .agentRelay,
             // 791n: moving a conversation ends a process of yours and starts one acting as you.
             .agentFromPlan, .agentFrom, .agentMoveShow, .agentMoveCancel,
             // 792: a group's record and its manager's seats are yours (a seat is a room membership made as you).
             .groupNew, .groupList, .groupShow, .groupAdd, .groupRemove, .groupDelete, .groupEdit, .groupStart, .groupStop,
             .helperPromote, .helperDemote, .groupSplitPlan, .groupSplit,
             // 942: restarting every session on an older doz at once is yours in v1 (an agent restarts one at a time,
             // `session-restart` under `agent.health`).
             .sessionsRestartOutdated:
            return .dozableOwn
        }
    }
}
