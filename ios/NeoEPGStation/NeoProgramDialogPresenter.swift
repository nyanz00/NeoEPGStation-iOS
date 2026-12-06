import UIKit

/// The Web GuideProgramDialog flow shared by the search results and the
/// program guide: related search, quick reservation, details/edit and the
/// change/cancel action for the active user's reservation.
@MainActor final class NeoProgramDialogPresenter {
  private weak var page: NeoPage?
  private(set) weak var dialog: NeoProgramDetailDialog?
  private var viewerNames: [Int: String]?
  private var namesTask: Task<Void, Never>?
  /// Encode modes for the quick reservation choice.
  var encodeModes: () -> [String] = { [] }
  /// Called before the related search page is pushed.
  var beforeRelatedSearch: (() -> Void)?

  init(page: NeoPage) { self.page = page }

  /// Account changes: close the dialog and forget cached user names.
  func reset() {
    dialog?.dismiss(animated: false); dialog = nil
    viewerNames = nil
    cancelLookup()
  }

  func cancelLookup() { namesTask?.cancel(); namesTask = nil }

  func present(program: NeoScheduledProgram, channel: NeoLiveChannel?, status: NeoProgramReserveStatus?,
    reservationNotice: String? = nil, api: NeoAPI, onTimeTap: (() -> Void)? = nil) {
    guard let page, let shell = page.shell, api.accountReady, page.presentedViewController == nil else { return }
    let session = NeoReservationSession(api)
    let bookingUserName = Int(api.viewer).flatMap { viewerID -> String? in
      guard viewerID > 0 else { return nil }
      return viewerNames?[viewerID] ?? shell.account?.currentName
    }
    let dialog = NeoProgramDetailDialog(program: program, channel: channel,
      logoURL: channel?.hasLogoData == true ? api.url("/channels/\(program.channelId)/logo") : nil,
      reservationLabel: reservationNotice ?? status?.label(inResult: false),
      reservationConflict: reservationNotice == nil && status?.primary == .conflict,
      reservationUsers: reservationNotice == nil ? reservationLabels(status, waiting: viewerNames == nil) : [],
      alwaysShowBroadcastDetails: api.alwaysShowProgramBroadcastDetails,
      bookingUserName: bookingUserName) { [weak self] in
        guard let self, let page = self.page, let shell = page.shell, session.hasSameIdentity(as: shell.api), api.accountReady,
              page.navigationController?.topViewController === page else { return }
        let related = NeoProgramSearchForm.related(to: program, includeChannel: api.programRelatedIncludesChannel,
          includeGenre: api.programRelatedIncludesGenre)
        beforeRelatedSearch?()
        shell.pushPage { NeoProgramSearchPage(shell: shell, relatedForm: related) }
      }
    dialog.onTimeTap = onTimeTap
    if reservationNotice != nil {
      // Web: while the reserve status is pending or failed every reservation action stays disabled.
    } else if status == nil {
      var users = (viewerNames ?? [:]).map { NeoViewer(id: $0.key, name: $0.value) }.filter { $0.id > 0 }.sorted { $0.id < $1.id }
      if let id = session.viewerID, !users.contains(where: { $0.id == id }) {
        users.append(NeoViewer(id: id, name: bookingUserName ?? "ユーザーID: \(id)"))
      }
      dialog.configureBooking(userID: session.viewerID, users: users,
        modes: encodeModes(), settings: api.quickReservationSettings,
        onSettingsChange: { [weak page] value in
          if session.hasSameIdentity(as: page?.shell?.api) { api.quickReservationSettings = value }
        }, onSubmit: { [weak self, weak dialog] id, settings in
          guard let self, let dialog else { return }
          perform(in: dialog, owner: session, success: "\(program.name)を予約しました", failure: "予約に失敗しました") { read in
            try await read.add(programID: program.id, options: settings.options(userID: id))
          }
        }, onDetails: { [weak self] in self?.openEditor(.program(program.id), owner: session) })
    } else if let viewerID = session.viewerID, let entry = status?.entries.first(where: { $0.item.userId == viewerID }) {
      let rule = entry.item.ruleId, id = entry.item.reserveId
      let action = NeoReservationAction(kind: entry.kind)
      var actionTitle: String?
      var handleAction: (() -> Void)?
      if entry.kind != .conflict {
        actionTitle = action.buttonTitle(ruleBased: rule != nil)
        handleAction = { [weak self, weak dialog] in
          guard let self, let dialog else { return }
          perform(in: dialog, owner: session, success: action.success(), failure: "予約の変更に失敗しました") { read in
            try await read.change(id, action: action)
          }
        }
      }
      dialog.configureExistingReservation(detailsTitle: rule == nil ? "詳細" : "編集", onDetails: { [weak self] in
        guard let self, let shell = self.page?.shell, session.hasSameIdentity(as: shell.api), session.api.accountReady else { return }
        if let rule { shell.pushPage { NeoProgramSearchPage(shell: shell, ruleID: rule) } }
        else { openEditor(.reservation(id), owner: session) }
      }, actionTitle: actionTitle, onAction: handleAction)
    }
    self.dialog = dialog
    page.view.endEditing(true)
    page.present(dialog, animated: !UIAccessibility.isReduceMotionEnabled)
    guard viewerNames == nil else { return }
    namesTask?.cancel()
    namesTask = Task { [weak self, weak dialog] in
      let values = try? await api.viewers()
      guard let self, !Task.isCancelled, session.hasSameIdentity(as: self.page?.shell?.api) else { return }
      if let values { viewerNames = Dictionary(values.users.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) }
      if self.dialog === dialog, reservationNotice == nil {
        if let status { dialog?.updateReservationUsers(reservationLabels(status, waiting: false, failed: values == nil)) }
        else if let values { dialog?.updateBookingUsers(values.users.filter { $0.id > 0 }) }
      }
      namesTask = nil
    }
  }

  private func openEditor(_ target: NeoManualReservationPage.Target, owner: NeoReservationSession) {
    guard let page, let shell = page.shell, owner.hasSameIdentity(as: shell.api), owner.api.accountReady,
      page.navigationController?.topViewController === page else { return }
    shell.pushPage { NeoManualReservationPage(shell: shell, target: target, owner: owner) }
  }

  private func perform(in dialog: NeoProgramDetailDialog, owner: NeoReservationSession,
    success: String, failure: String, action: @escaping (NeoReservationSession) async throws -> Void) {
    guard self.dialog === dialog, owner.hasSameIdentity(as: page?.shell?.api), owner.api.accountReady else { return }
    let session = NeoReservationSession(owner.api)
    dialog.setReservationBusy(true)
    Task { [weak self, weak dialog] in
      do {
        try await action(session)
        guard let self, let shell = page?.shell, session.hasSameIdentity(as: shell.api) else { return }
        dialog?.finishReservationAction()
        NotificationCenter.default.post(name: .neoReservationsChanged, object: session.api)
        shell.recordingNotice(success)
      } catch {
        guard let self, let shell = page?.shell, session.hasSameIdentity(as: shell.api) else { return }
        dialog?.setReservationBusy(false)
        shell.recordingNotice("\(failure): \(error.localizedDescription)", error: true)
      }
    }
  }

  private func reservationLabels(_ status: NeoProgramReserveStatus?, waiting: Bool, failed: Bool = false) -> [String] {
    status?.entries.map { entry in
      let user: String
      if waiting { user = "ユーザー読込中…" }
      else if failed { user = "予約ユーザー取得失敗" }
      else if let id = entry.item.userId { user = viewerNames?[id] ?? "ユーザーID: \(id)" }
      else { user = "ユーザー未指定" }
      return "\(user)・\(entry.kind.label)"
    } ?? []
  }
}
