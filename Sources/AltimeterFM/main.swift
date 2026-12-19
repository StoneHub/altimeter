import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Wire Protocol (stdin JSON -> stdout JSON)

struct ProbeItem: Codable {
    var kind: String // "pr" or "issue"
    var repo: String
    var number: Int
    var state: String // "OPEN", "MERGED", "CLOSED"
    var mergedAt: String?
    var closedAt: String?
    var reviewDecision: String?
    var mergeStateStatus: String?
    var title: String?
}

struct TaskInput: Codable {
    var id: String
    var title: String
    var group: String
    var why: String
    var you: String?
    var currentLoad: String?
    var previousUpdated: String?
    var created: String?
    var waiting: Bool
    var probes: [ProbeItem]
}

struct SwarmRequest: Codable {
    var maxConcurrency: Int?
    var tasks: [TaskInput]
}

struct TaskVerdict: Codable {
    var id: String
    var action: String // "done", "update", "keep"
    var updated: String?
    var load: String // "low", "med", "high"
    var reason: String
}

struct SwarmResponse: Codable {
    var engine: String
    var workerCount: Int
    var summary: String
    var verdicts: [TaskVerdict]
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct FMTaskAssessment {
    @Guide(description: "Set true ONLY if every linked PR/issue in the live probes is MERGED or CLOSED.")
    var allProbesClosed: Bool

    @Guide(description: "Set true if the live probes show a meaningful status change worth noting on the task.")
    var hasMeaningfulChange: Bool

    @Guide(description: "One concise factual sentence describing the live status change (under 140 chars), or empty string if nothing changed.")
    var updatedNote: String

    @Guide(description: "Human cognitive load required to decide or finish this task: low, med, or high.", .anyOf(["low", "med", "high"]))
    var load: String

    @Guide(description: "Short 4-8 word reason for this verdict.")
    var reason: String
}

@available(macOS 26.0, *)
@Generable
struct FMSwarmSummary {
    @Guide(description: "One ultra-concise summary line under 95 characters covering closed and updated counts.")
    var headline: String
}

@available(macOS 26.0, *)
enum AppleFMSwarm {
    static func run(request: SwarmRequest) async throws -> SwarmResponse {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            throw NSError(domain: "AltimeterFM", code: 2, userInfo: [NSLocalizedDescriptionKey: "Apple Foundation Models unavailable: \(model.availability)"])
        }

        let maxWorkers = max(1, min(request.maxConcurrency ?? 4, 6))
        let tasks = request.tasks
        var resultsByID: [String: TaskVerdict] = [:]

        // Bounded fan-out: 1 fresh LanguageModelSession per task (keeps each context ~250-450 tokens, well inside 4K).
        await withTaskGroup(of: TaskVerdict.self) { group in
            var nextIdx = 0
            func enqueue() {
                guard nextIdx < tasks.count else { return }
                let task = tasks[nextIdx]
                nextIdx += 1
                group.addTask {
                    await evaluateOne(task: task)
                }
            }
            for _ in 0..<min(maxWorkers, tasks.count) { enqueue() }
            while let verdict = await group.next() {
                resultsByID[verdict.id] = verdict
                enqueue()
            }
        }

        let orderedVerdicts = tasks.compactMap { resultsByID[$0.id] }
        let summary = await reduceSummary(verdicts: orderedVerdicts, total: tasks.count)

        return SwarmResponse(
            engine: "apple-fm",
            workerCount: min(maxWorkers, max(1, tasks.count)),
            summary: summary,
            verdicts: orderedVerdicts
        )
    }

    static func evaluateOne(task: TaskInput) async -> TaskVerdict {
        // Hard deterministic facts from live probes: only treat a closed/merged PR as closing this task
        // when it merged/closed AFTER the task was created (avoids falsely closing tasks that link an older reference PR).
        let createdAt = task.created ?? ""
        let allClosed = !task.probes.isEmpty && task.probes.allSatisfy { p in
            guard p.state == "MERGED" || p.state == "CLOSED" else { return false }
            let stamp = p.mergedAt ?? p.closedAt ?? ""
            return createdAt.isEmpty || stamp.isEmpty || stamp >= createdAt
        }
        let probeLines = task.probes.isEmpty
            ? "No GitHub PR/issue links attached."
            : task.probes.map { p in
                var parts = ["\(p.kind.uppercased()) \(p.repo)#\(p.number): state=\(p.state)"]
                if let m = p.mergedAt, !m.isEmpty { parts.append("mergedAt=\(m)") }
                if let r = p.reviewDecision, !r.isEmpty { parts.append("review=\(r)") }
                if let ms = p.mergeStateStatus, !ms.isEmpty { parts.append("mergeState=\(ms)") }
                return parts.joined(separator: " ")
            }.joined(separator: "\n")

        let instructions = """
        You are a fast, strict task-triage micro-agent for Altimeter.
        Evaluate ONE task against its live GitHub probe results.
        Never invent facts. Never claim a PR is merged unless state=MERGED in the probe.
        Estimate human cognitive load: low (quick 1-click/merge/delete), med (focused review/test), high (design/release decision).
        """

        let prompt = """
        Task: \(task.title)
        Group: \(task.group) | Waiting: \(task.waiting) | Current load: \(task.currentLoad ?? "unset")
        Context: \(task.why.prefix(260))
        Previous update: \(task.previousUpdated ?? "none")
        Live probes:
        \(probeLines)
        """

        do {
            let session = LanguageModelSession(instructions: instructions)
            let reply = try await session.respond(to: prompt, generating: FMTaskAssessment.self)
            let a = reply.content
            let load = ["low", "med", "high"].contains(a.load.lowercased()) ? a.load.lowercased() : (task.currentLoad ?? "med")

            // Deterministic safety rail: only allow "done" when live probes actually verify every linked PR/issue is closed/merged.
            if allClosed && !task.waiting {
                return TaskVerdict(
                    id: task.id,
                    action: "done",
                    updated: a.updatedNote.isEmpty ? "Linked PR/issue merged or closed." : String(a.updatedNote.prefix(160)),
                    load: load,
                    reason: a.reason.isEmpty ? "All linked PRs/issues closed" : a.reason
                )
            }

            let trimmedNote = a.updatedNote.trimmingCharacters(in: .whitespacesAndNewlines)
            let loadChanged = (task.currentLoad == nil || task.currentLoad?.isEmpty == true)
            if (a.hasMeaningfulChange && !trimmedNote.isEmpty && trimmedNote != task.previousUpdated) || loadChanged {
                return TaskVerdict(
                    id: task.id,
                    action: "update",
                    updated: (a.hasMeaningfulChange && !trimmedNote.isEmpty) ? String(trimmedNote.prefix(160)) : nil,
                    load: load,
                    reason: a.reason.isEmpty ? "Refreshed status/load" : a.reason
                )
            }

            return TaskVerdict(
                id: task.id,
                action: "keep",
                updated: nil,
                load: load,
                reason: a.reason.isEmpty ? "Still current" : a.reason
            )
        } catch {
            // Clean deterministic fallback for this single task if Apple FM rejects/fails
            if allClosed && !task.waiting {
                return TaskVerdict(id: task.id, action: "done", updated: "Linked PR/issue merged or closed.", load: task.currentLoad ?? "low", reason: "Verified closed via gh")
            }
            return TaskVerdict(id: task.id, action: "keep", updated: nil, load: task.currentLoad ?? "med", reason: "FM fallback: \(error.localizedDescription.prefix(50))")
        }
    }

    static func reduceSummary(verdicts: [TaskVerdict], total: Int) async -> String {
        let closed = verdicts.filter { $0.action == "done" }
        let updated = verdicts.filter { $0.action == "update" }
        let fallback = "Checked \(total) tasks: \(closed.count) closed, \(updated.count) updated."
        if closed.isEmpty && updated.isEmpty {
            return "All \(total) open tasks are up to date."
        }

        let reportLines = (closed + updated).prefix(10).map { v in
            "[\(v.action)] \(v.id): \(v.reason)"
        }.joined(separator: "\n")

        do {
            let session = LanguageModelSession(instructions: "Summarize task catch-up results in one crisp factual line under 90 characters. No filler.")
            let reply = try await session.respond(
                to: "Total checked: \(total). Closed: \(closed.count). Updated: \(updated.count).\n\(reportLines)",
                generating: FMSwarmSummary.self
            )
            let line = reply.content.headline.trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? fallback : String(line.prefix(105))
        } catch {
            return fallback
        }
    }
}
#endif

@main
enum AltimeterFMMain {
    static func main() async {
        do {
            let inputData = FileHandle.standardInput.readDataToEndOfFile()
            let request = try JSONDecoder().decode(SwarmRequest.self, from: inputData)
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let response = try await AppleFMSwarm.run(request: request)
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let out = try enc.encode(response)
                FileHandle.standardOutput.write(out)
                FileHandle.standardOutput.write(Data([0x0A]))
                return
            }
            #endif
            fputs("Apple Foundation Models requires macOS 26+.\n", stderr)
            exit(2)
        } catch {
            fputs("AltimeterFM error: \(error)\n", stderr)
            exit(1)
        }
    }
}
