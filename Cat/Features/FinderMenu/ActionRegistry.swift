/// Current action settings and Finder selection at click time.
struct ActionContext {
    let action: RCAction
    let target: [String]
    let trigger: MenuTrigger
    let optionKeyPressed: Bool
    var destinationID: String?
}

@MainActor
struct ActionRegistry {
    /// Commands receive their service at invocation to avoid a retain cycle.
    typealias Command = @MainActor (ActionService, ActionContext) async -> Void
    let commands: [String: Command]

    subscript(id: String) -> Command? { commands[id] }

    static let standard: ActionRegistry = {
        var commands: [String: Command] = [
            RCAction.copyToID: { await $0.transfer($1, move: false) },
            RCAction.moveToID: { await $0.transfer($1, move: true) },
            RCAction.copyPath.id: { $0.copyPath($1.target) },
            RCAction.deleteDirect.id: { service, context in
                await service.deleteFoldorFile(context.target, context.trigger.rawValue,
                                              optionKeyPressed: context.optionKeyPressed)
            },
            RCAction.hideFileDir.id: { await $0.hideFilesAndDirs($1.target, $1.trigger.rawValue) },
            RCAction.unhideFileDir.id: { await $0.unhideFilesAndDirs($1.target, $1.trigger.rawValue) },
            RCAction.airdrop.id: { await $0.showAirDrop($1.target, $1.trigger.rawValue) },
            RCAction.checksum.id: { await $0.showChecksums($1.target) },
            RCAction.pgpEncryptID: { service, context in
                guard context.trigger == .contextualItems, context.action.enabled else { return }
                await service.showPGPEncryption(context.target)
            },
            RCAction.compressZipSeparately.id: archive(.zip, separately: true),
            RCAction.compressSevenZipSeparately.id: archive(.sevenZip, separately: true),
            RCAction.compressZipAndDelete.id: archive(.zip, deleteSources: true),
            RCAction.compressSevenZipAndDelete.id: archive(.sevenZip, deleteSources: true),
            RCAction.compressZipSeparatelyAndDelete.id: archive(.zip, separately: true, deleteSources: true),
            RCAction.compressSevenZipSeparatelyAndDelete.id: archive(.sevenZip, separately: true, deleteSources: true),
        ]
        // Includes legacy encrypted shortcuts. Disk images use the custom form.
        for operation in ArchiveOperation.allCases where RCAction.archiveIDs.contains(operation.rawValue) {
            commands[operation.rawValue] = archive(operation)
        }
        return ActionRegistry(commands: commands)
    }()

    private static func archive(_ operation: ArchiveOperation, separately: Bool = false,
                                deleteSources: Bool = false) -> Command {
        { service, context in
            guard context.action.enabled, context.trigger == .contextualItems else { return }
            await service.showArchives(context.target, operation: operation, separately: separately,
                                       deletesSourcesAfterSuccess: deleteSources)
        }
    }
}
