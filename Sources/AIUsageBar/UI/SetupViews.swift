import SwiftUI

// ─── Setup: no credentials ────────────────────────────────────────────────────
// Usage is read from the credentials the local tool writes after sign-in
// (Claude Code, Codex CLI), so the fix is to install and sign in to that tool.

private struct SetupStep: View {
    let number: Int
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .frame(width: 20, height: 20)
                .background(Circle().fill(color.opacity(0.15)))
            Text(.init(text))
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

private struct StateHeader: View {
    let icon: String
    let title: String
    let message: String
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(color.opacity(0.12)).frame(width: 64, height: 64)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(color)
            }
            .padding(.bottom, 16)

            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.white)
                .padding(.bottom, 6)

            Text(.init(message))
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
    }
}

private struct WideButton: View {
    let icon: String?
    let title: String
    let primary: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(primary ? .black : .white.opacity(0.85))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(primary ? color : bgCard))
        }
        .buttonStyle(.plain)
    }
}

struct SetupView: View {
    let provider: ProviderID
    let reason: String?
    let onRetry: () -> Void

    private static let claudeCodeURL = URL(string: "https://claude.com/claude-code")!
    private static let extensionURL = URL(string: "https://marketplace.visualstudio.com/items?itemName=anthropic.claude-code")!
    private static let codexURL = URL(string: "https://github.com/openai/codex")!

    private var steps: [String] {
        switch provider {
        case .claude:
            return ["Install Claude Code or the VS Code extension",
                    "Sign in with your Claude account",
                    "Click Try Again below"]
        case .codex:
            return ["Install the Codex CLI (`brew install codex` or `npm i -g @openai/codex`)",
                    "Run `codex login` and choose Sign in with ChatGPT",
                    "Click Try Again below"]
        }
    }

    var body: some View {
        let color = provider.accent
        VStack(spacing: 0) {
            StateHeader(
                icon: "terminal.fill",
                title: "Connect \(provider.toolName)",
                message: reason ?? (provider == .claude
                    ? "Usage is read from Claude Code. Install it — or the VS Code extension — and sign in to start tracking."
                    : "Usage is read from the Codex CLI's ChatGPT sign-in. Install it and sign in with your ChatGPT account."),
                color: color)
                .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    SetupStep(number: i + 1, text: step, color: color)
                }
            }
            .card()
            .padding(.bottom, 16)

            if provider == .claude {
                WideButton(icon: "arrow.down.circle.fill", title: "Install Claude Code", primary: true, color: color) {
                    NSWorkspace.shared.open(Self.claudeCodeURL)
                }
                .padding(.bottom, 8)
                WideButton(icon: "puzzlepiece.extension.fill", title: "Get VS Code Extension", primary: false, color: color) {
                    NSWorkspace.shared.open(Self.extensionURL)
                }
                .padding(.bottom, 14)
            } else {
                WideButton(icon: "arrow.down.circle.fill", title: "Get the Codex CLI", primary: true, color: color) {
                    NSWorkspace.shared.open(Self.codexURL)
                }
                .padding(.bottom, 14)
            }

            Button("Try Again", action: onRetry)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.4))
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
    }
}

// ─── Expired / locked ─────────────────────────────────────────────────────────
// Credentials exist but the token is rejected (401) or can't be read (Keychain
// locked). The tool refreshes it the next time it runs.

struct ExpiredView: View {
    let provider: ProviderID
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            StateHeader(
                icon: "clock.arrow.circlepath",
                title: "Session expired",
                message: provider == .claude
                    ? "Your Claude Code token expired or the Keychain is locked. Run any Claude Code command to refresh it, then try again."
                    : "Your Codex sign-in expired. Run `codex` once to refresh it, then try again.",
                color: provider.accent)
                .padding(.bottom, 22)

            WideButton(icon: nil, title: "Try Again", primary: true, color: provider.accent, action: onRetry)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }
}
