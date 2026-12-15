import SwiftUI

struct SetupView: View {
    static let profileSize = CGSize(width: 340, height: 306)
    static let workSize = CGSize(width: 340, height: 460)

    @EnvironmentObject var store: AppStore
    @EnvironmentObject private var actions: RootActions
    @FocusState private var salaryFocused: Bool
    @State private var draft: SettingsDraft
    @State private var editingProfile = true
    let chooseAvatar: ProfileAvatarPicker
    let resize: (CGSize) -> Void

    init(settings: AppSettings, chooseAvatar: @escaping ProfileAvatarPicker, resize: @escaping (CGSize) -> Void) {
        var draft = SettingsDraft(settings)
        if settings.monthlySalary == 0 { draft.salary = "" }
        _draft = State(initialValue: draft)
        self.chooseAvatar = chooseAvatar
        self.resize = resize
    }

    var body: some View {
        let size = editingProfile ? Self.profileSize : Self.workSize
        ScrollView {
            if editingProfile {
                profileStep
            } else {
                workStep
            }
        }
        .scrollIndicators(.never)
        .liquidScrollEdge(.vertical)
        .frame(width: size.width, height: size.height)
        .tint(Theme.accent)
        .liquidGlassButtonStyle()
        .textFieldStyle(.roundedBorder)
    }

    private var profileStep: some View {
        VStack(alignment: .leading, spacing: 11) {
            heading("个人信息", detail: "头像和昵称会显示在菜单栏弹窗里。")
            ProfileEditor(profile: $draft.values.profile, chooseAvatar: chooseAvatar)
            Divider()
            PrivacyPasswordRow(isSet: store.hasPrivacyPassword, action: actions.managePrivacyPassword)

            if !draft.values.profile.hasValidNickname {
                Text(AppSettings.Issue.nickname.message)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .systemRed))
            }

            HStack {
                Spacer()
                Button("下一步") {
                    editingProfile = false
                    resize(Self.workSize)
                }
                .liquidGlassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.values.profile.hasValidNickname)
            }
        }
        .padding(18)
    }

    private var workStep: some View {
        let result = draft.resolved()
        let candidate = try? result.get()
        return VStack(alignment: .leading, spacing: 11) {
            heading("收入与作息", detail: "填写月薪和作息，开始记录收入。")

            VStack(alignment: .leading, spacing: 0) {
                SettingsRow("税前月薪") {
                    HStack(spacing: 5) {
                        Text("¥").foregroundStyle(.secondary)
                        TextField("税前月薪", text: $draft.salary, prompt: Text("10000"))
                            .accessibilityLabel("税前月薪")
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($salaryFocused)
                            .onSubmit(startNow)
                            .frame(width: 112)
                    }
                }
                Divider()
                SettingsRow("工作班次") {
                    SettingsTimeRange(start: $draft.start, end: $draft.end, labels: ("上班时间", "下班时间"))
                }
                Divider()
                SettingsRow("扣除午休") {
                    Toggle("扣除午休", isOn: $draft.values.lunchEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                if draft.values.lunchEnabled {
                    SettingsRow("午休时段") {
                        SettingsTimeRange(start: $draft.lunchStart, end: $draft.lunchEnd,
                                          labels: ("午休开始", "午休结束"))
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("每周出勤日")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    SettingsWeekdayPicker(days: $draft.values.weekdays)
                }
                .padding(.vertical, 10)
            }

            preview(result)

            GlassGroup(spacing: 10) {
                HStack {
                    Button("上一步") {
                        editingProfile = true
                        resize(Self.profileSize)
                    }
                    Spacer()
                    Button(store.isConfigured ? "应用设置" : "开始搬砖", action: startNow)
                        .liquidGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled((candidate?.monthlySalary ?? 0) <= 0)
                }
            }
        }
        .padding(18)
        .onAppear { salaryFocused = true }
    }

    private func heading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func preview(_ result: Result<AppSettings, AppSettings.Issue>) -> some View {
        if case .success(let settings) = result, settings.monthlySalary > 0 {
            let days = store.workdaysThisMonth(for: settings)
            let dayRate = days > 0 ? settings.monthlySalary / Double(days) : 0
            VStack(alignment: .leading, spacing: 4) {
                Text("税前计薪预览").font(.system(size: 12, weight: .semibold))
                Text("本月出勤 \(days) 天 · 日薪 ¥\(Fmt.money(dayRate)) · 每秒 ¥\(Fmt.perSecond(dayRate / settings.dailyWorkSeconds))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .liquidGlassSurface(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                fallbackFill: Color.primary.opacity(0.045))
        } else if draft.salary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("填写月薪后可预览计薪结果。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else {
            let issue = if case .failure(let issue) = result { issue.message } else { "请输入大于 0 的月薪。" }
            Text(issue)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func startNow() {
        let firstSetup = !store.hasConfiguredIncome
        guard case .success(let settings) = draft.resolved(),
              settings.monthlySalary > 0, store.applySettings(settings) == nil else { return }
        actions.finishSetup(firstSetup)
    }
}
