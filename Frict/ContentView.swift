import SwiftUI

let privacyPolicyURL = URL(string: "https://privacy.frict.app/")!
let licenseURL = URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!
let issuesURL = URL(string: "https://github.com/frict-auth/frict-ios/issues")!

let accountsExplanation =
  "Each account approves sign-ins with the unlock chosen when it was added. To change it, "
  + "remove the account and add it again."
let updateRequiredText =
  "This version of Frict is too old for the server. Install the newer version, then open "
  + "Frict to approve sign-ins."

struct ContentView: View {
  @Bindable var model: AppModel

  var body: some View {
    NavigationStack {
      Group {
        switch model.screen {
        case .accounts: AccountsView(model: model)
        case .enroll: EnrollView(model: model)
        case .scanning:
          QRScannerView(onCode: model.scanned)
            .ignoresSafeArea()
            .toolbar {
              Button("Cancel") { model.screen = .enroll }
            }
        case .name(let account): NameView(model: model, account: account)
        }
      }
      .navigationTitle("Frict")
      .safeAreaInset(edge: .top) {
        if model.updateRequired { UpdateBanner() }
      }
      .safeAreaInset(edge: .bottom) { Footer(model: model) }
      .sheet(isPresented: $model.showingAbout) { AboutView() }
    }
  }
}

/// No App Store or TestFlight listing exists yet, so the banner only says what to do.
struct UpdateBanner: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Update Frict").font(.headline)
      Text(updateRequiredText).font(.subheadline)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    .background(.orange.opacity(0.2))
  }
}

struct Footer: View {
  @Bindable var model: AppModel

  var body: some View {
    VStack(spacing: 2) {
      HStack(spacing: 24) {
        Link("Privacy policy", destination: privacyPolicyURL)
        Button("About") { model.showingAbout = true }
      }
      .font(.footnote)
      Text(versionLine()).font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 6)
    .background(.bar)
  }
}

struct AboutView: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Text(versionLine())
        Text("Copyright (C) 2026 Geoffrey Freeman")
        Text(
          "Frict is free, open-source software, licensed under the GNU GPL v3.0. It is provided "
            + "as is, without warranty of any kind, and without any promise of support. "
            + "Suggestions and bug reports are welcome as GitHub issues.")
        Link("License text (GNU GPL v3.0)", destination: licenseURL)
        Link("GitHub issues", destination: issuesURL)
      }
      .navigationTitle("About Frict")
      .toolbar { Button("Close") { dismiss() } }
    }
  }
}

struct AccountsView: View {
  @Bindable var model: AppModel

  var body: some View {
    let pending = model.accounts.filter {
      model.state($0).challenge != nil && model.state($0).keyLost == nil
    }
    List {
      if model.returnHint {
        Section { Text(returnHintText) }
      }
      Section {
        if pending.isEmpty {
          Text("No sign-in requests").foregroundStyle(.secondary)
        }
        ForEach(pending, id: \.keys) { account in
          if let challenge = model.state(account).challenge {
            ChallengeCard(model: model, account: account, challenge: challenge)
          }
        }
      }
      Section {
        ForEach(model.accounts, id: \.keys) { AccountRow(model: model, account: $0) }
      } header: {
        Text("Accounts")
      } footer: {
        Text(accountsExplanation)
      }
      if let message = model.message {
        Section { Text(message) }
      }
      Section {
        Button("Add an account") {
          model.message = nil
          model.returnHint = false
          model.screen = .enroll
        }
        .disabled(model.busy)
      }
    }
    .alert(
      "Remove \(model.confirmingRemove?.label ?? "")?",
      isPresented: present(\.confirmingRemove), presenting: model.confirmingRemove
    ) { account in
      Button("Remove", role: .destructive) { Task { await model.remove(account) } }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(
        "Removes this phone from the account on its server, then deletes the account's keys "
          + "here. This phone can't approve its sign-ins until enrolled again. Other accounts "
          + "stay.")
    }
    .alert(
      "The server could not be told", isPresented: present(\.serverNotTold),
      presenting: model.serverNotTold
    ) { notTold in
      Button("Remove anyway", role: .destructive) { model.removeAnyway(notTold.account) }
      Button("Cancel", role: .cancel) {}
    } message: { notTold in
      Text(
        "Could not remove this phone on the server: \(notTold.reason). Remove anyway deletes "
          + "the account from this phone now and tells its server each time Frict opens, "
          + "until the server confirms.")
    }
    .alert(
      "This account can't approve sign-ins", isPresented: present(\.explainingKeyLoss),
      presenting: model.explainingKeyLoss
    ) { account in
      Button("Remove this account", role: .destructive) { model.confirmingRemove = account }
      Button("Cancel", role: .cancel) {}
    } message: { account in
      if let lost = model.state(account).keyLost {
        Text(keyLostExplanation(lost, account.unlockMode))
      }
    }
  }

  /// Shown while `field` is set; dismissing clears it.
  private func present<T>(_ field: ReferenceWritableKeyPath<AppModel, T?>) -> Binding<Bool> {
    Binding(
      get: { model[keyPath: field] != nil },
      set: { if !$0 { model[keyPath: field] = nil } })
  }
}

/// Label, host and any trouble on the left; the unlock mode's icons and the menu on the right.
struct AccountRow: View {
  @Bindable var model: AppModel
  let account: Account

  var body: some View {
    let state = model.state(account)
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(account.label).lineLimit(1).truncationMode(.middle)
        Text(account.host).font(.subheadline).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
        if state.keyLost != nil {
          Button("This account can't approve sign-ins") { model.explainingKeyLoss = account }
            .buttonStyle(.borderless).font(.subheadline).foregroundStyle(.red)
        } else if let error = state.pollError {
          Text("Could not check for sign-in requests: \(error)").font(.subheadline)
            .foregroundStyle(.red)
        }
        if let status = state.status { Text(status).font(.subheadline) }
      }
      Spacer()
      if state.keyLost != nil {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
          .accessibilityHidden(true)
      } else {
        UnlockIcons(mode: account.unlockMode)
      }
      Menu {
        Button("Remove…", role: .destructive) { model.confirmingRemove = account }
      } label: {
        Image(systemName: "ellipsis.circle").accessibilityLabel("More for \(account.label)")
      }
      .disabled(model.busy)
    }
  }
}

struct UnlockIcons: View {
  let mode: UnlockMode

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: "faceid")
      if mode == .biometryOrPasscode { Image(systemName: "lock") }
    }
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(approvesWith(mode))
  }
}

func approvesWith(_ mode: UnlockMode) -> String {
  switch mode {
  case .biometryOrPasscode: "Approves with Face ID, Touch ID or passcode"
  case .biometryOnly: "Approves with Face ID or Touch ID only"
  }
}

struct ChallengeCard: View {
  @Bindable var model: AppModel
  let account: Account
  let challenge: Challenge

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Sign-in request").font(.caption).foregroundStyle(.tint)
      Text("For \(account.label)").font(.title3).lineLimit(2).truncationMode(.middle)
        .accessibilityAddTraits(.isHeader)
      Group {
        if !challenge.username.isEmpty { Text("User: \(challenge.username)") }
        if !challenge.ipaddr.isEmpty { Text("From: \(challenge.ipaddr)") }
        ForEach(Array(challenge.pushinfo.enumerated()), id: \.offset) { item in
          Text("\(item.element.name): \(item.element.value)")
        }
        if !challenge.type.isEmpty { Text(challenge.type) }
      }
      .font(.subheadline).foregroundStyle(.secondary)
      Button {
        answer(.approve)
      } label: {
        Text("Approve").frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .padding(.top, 8)
      HStack {
        Button {
          answer(.deny)
        } label: {
          Text("Deny").frame(maxWidth: .infinity)
        }
        Button(role: .destructive) {
          answer(.notMe)
        } label: {
          Text("Not me").frame(maxWidth: .infinity)
        }
      }
      .buttonStyle(.bordered)
    }
    .disabled(model.busy)
    .padding(.vertical, 4)
  }

  private func answer(_ answer: Answer) {
    Task { await model.answer(account, answer) }
  }
}

struct EnrollView: View {
  @Bindable var model: AppModel

  var body: some View {
    Form {
      Section("Activation link") {
        TextField("frict://enroll?…", text: $model.link, axis: .vertical)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("link")
        Button("Scan QR code") { Task { await model.scan() } }
      }
      Section("Unlock with") {
        Picker("Unlock with", selection: $model.mode) {
          ForEach(UnlockMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      Section {
        Button("Enroll") { Task { await model.enroll() } }
          .disabled(model.busy || model.link.isEmpty)
        if let message = model.message {
          Text(message).foregroundStyle(.red)
        }
      }
      if !model.accounts.isEmpty {
        Button("Cancel") {
          model.message = nil
          model.screen = .accounts
        }
      }
    }
  }
}

struct NameView: View {
  @Bindable var model: AppModel
  let account: Account

  var body: some View {
    Form {
      if model.returnHint {
        Section { Text(returnHintText) }
      }
      Section("Name this account") {
        TextField(account.label, text: $model.label)
      }
      Button("Save") { model.saveName(account) }
      if let message = model.message {
        Text(message).foregroundStyle(.red)
      }
    }
  }
}

func versionLine(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
  let version = info["CFBundleShortVersionString"] as? String ?? "?"
  let build = info["CFBundleVersion"] as? String ?? "?"
  return "Frict \(version) (\(build))"
}
