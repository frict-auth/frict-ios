import SwiftUI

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
    }
  }
}

struct AccountsView: View {
  @Bindable var model: AppModel

  var body: some View {
    List {
      ForEach(model.accounts, id: \.keys.device) { account in
        VStack(alignment: .leading) {
          Text(account.label)
          Text(account.unlockMode.title).font(.footnote).foregroundStyle(.secondary)
        }
      }
      Section {
        Button("Add account") { model.screen = .enroll }
      } footer: {
        Text(versionLine())
      }
    }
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
      } footer: {
        Text(versionLine())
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
  return "Version \(version) (\(build))"
}
