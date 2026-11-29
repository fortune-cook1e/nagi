import SwiftUI

enum PrivateAccessPurpose: String, Identifiable {
    case setup, unlock, changePIN, enable, disable, trashSetup, trashUnlock
    var id: String { rawValue }
}

struct PrivateAccessView: View {
    @Environment(\.dismiss) private var dismiss
    let vault: PrivateVault
    let purpose: PrivateAccessPurpose
    var onSuccess: () -> Void = {}
    @State private var pin = ""
    @State private var firstPIN: String?
    @State private var resetAuthorized = false
    @State private var busy = false
    @FocusState private var focused: Bool
    private var isTrash: Bool { purpose == .trashSetup || purpose == .trashUnlock }
    private var biometricReason: String { isTrash ? "解锁 Nagi 的回收站" : "解锁 Nagi 的私密空间" }
    private var creating: Bool { purpose == .setup || purpose == .trashSetup || resetAuthorized }

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .foregroundStyle(NagiStyle.secondary)
            }
            NagiIconView(creating ? .keyRound : .shieldCheck, size: 40)
                .foregroundStyle(NagiStyle.accent)
                .padding(.top, 12)
            Text(title).font(.title2.weight(.medium))
            Text(creating ? "设置独立于手机锁屏密码的 4 位数字密码。" : "验证身份后继续。")
                .font(.subheadline).foregroundStyle(NagiStyle.secondary)
                .multilineTextAlignment(.center)
            if creating || purpose != .changePIN {
                SecureField(firstPIN == nil ? "4 位数字密码" : "再次输入密码", text: $pin)
                    .keyboardType(.numberPad)
                    .font(.title2.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .padding(18)
                    .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                    .focused($focused)
                    .onChange(of: pin) { _, value in
                        pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(4))
                    }
                Button(creating ? (firstPIN == nil ? "下一步" : "确认密码") : "使用密码解锁") { submitPIN() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(pin.count != 4 || busy || !vault.storageAvailable)
            }
            if !creating && (vault.faceEnabled || purpose == .changePIN) {
                Button {
                    Task { await biometrics() }
                } label: {
                    NagiIconLabel(
                        title: purpose == .changePIN ? "通过 Face ID 重设密码" : "使用 Face ID",
                        icon: .scanFace
                    )
                }
                .buttonStyle(.bordered).controlSize(.large).disabled(busy)
            }
            if (purpose == .unlock || purpose == .trashUnlock) && !creating {
                Button("忘记密码？使用 Face ID 重设") {
                    Task {
                        busy = true
                        if await vault.unlockWithBiometrics(reason: biometricReason) { resetAuthorized = true; firstPIN = nil; pin = "" }
                        busy = false
                    }
                }
                .font(.footnote).foregroundStyle(NagiStyle.secondary)
            }
            if let error = vault.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            if busy { ProgressView() }
            Spacer(minLength: 0)
        }
        .padding(28)
        .background(NagiStyle.background)
        .preferredColorScheme(.dark)
        .tint(NagiStyle.accent)
        .interactiveDismissDisabled(busy)
        .onDisappear { if vault.isAuthenticating { vault.lock() } }
        .task {
            vault.errorMessage = nil
            if (purpose == .unlock || purpose == .trashUnlock) && vault.faceEnabled { await biometrics() }
        }
    }

    private var title: String {
        if creating { return firstPIN == nil ? (isTrash ? "设置四位密码" : "设置私密密码") : (isTrash ? "确认四位密码" : "确认私密密码") }
        switch purpose {
        case .trashUnlock: return "解锁回收站"
        case .changePIN: return "重设私密密码"
        case .disable: return "关闭私密空间"
        case .enable: return "重新开启私密空间"
        default: return "解锁私密空间"
        }
    }

    private func submitPIN() {
        if creating {
            if firstPIN == nil { firstPIN = pin; pin = ""; vault.errorMessage = nil; return }
            guard firstPIN == pin else { vault.errorMessage = "两次密码不一致，请重新确认。"; pin = ""; return }
            do { try vault.configure(pin: pin, enablePrivate: !isTrash); finish() }
            catch { vault.errorMessage = (error as? LocalizedError)?.errorDescription ?? "无法保存密码。" }
        } else if vault.unlock(pin: pin) { finish() }
        else { pin = "" }
    }

    private func biometrics() async {
        busy = true
        focused = false
        if await vault.unlockWithBiometrics(reason: biometricReason) {
            if purpose == .changePIN { resetAuthorized = true; firstPIN = nil; pin = "" }
            else { finish() }
        }
        busy = false
    }

    private func finish() {
        if purpose == .disable { vault.setEnabled(false) }
        if purpose == .enable { vault.setEnabled(true) }
        onSuccess()
        dismiss()
    }
}
