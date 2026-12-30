//
//  CyanideHomeRuntime.swift
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  Shared helpers for the ported Cyanide Home/SpringBoard/Lock Screen tweaks.
//  Logic adapted from Cyanide (AGPL-3.0, github.com/kolbicz/Cyanide).
//

import SwiftUI

private func chLogTrampoline(_ msg: UnsafePointer<CChar>?) {
    guard let msg else { return }
    let line = String(cString: msg)
    DispatchQueue.main.async {
        laramgr.shared.logmsg(line)
    }
}

enum CyanideHomeRuntime {
    private static var didBootstrap = false

    static func bootstrap() {
        if didBootstrap { return }
        didBootstrap = true
        ch_set_log_callback(chLogTrampoline)
    }

    /// Binds the global CHRemote session to lara's current SpringBoard RemoteCall.
    @discardableResult
    static func bind(_ mgr: laramgr) -> Bool {
        bootstrap()
        guard mgr.rcready, let proc = mgr.sbProc else { return false }
        ch_remote_set_session(proc)
        return true
    }

    /// Runs a SpringBoard RemoteCall action off the main thread and reports the
    /// result on the main thread. The session is re-bound on the worker thread.
    static func runSpringBoard(_ mgr: laramgr, name: String,
                               work: @escaping () -> Bool,
                               completion: @escaping (Bool) -> Void) {
        bootstrap()
        guard mgr.rcready, let proc = mgr.sbProc else {
            Alertinator.shared.alert(title: L("RemoteCall Not Ready"),
                                     body: L("Initialize RemoteCall on SpringBoard first (Applying tab)."))
            completion(false)
            return
        }
        mgr.logmsg("(ch) \(name)...")
        DispatchQueue.global(qos: .userInitiated).async {
            ch_remote_set_session(proc)
            let ok = work()
            DispatchQueue.main.async {
                mgr.logmsg("(ch) \(name) -> \(ok ? "ok" : "failed")")
                completion(ok)
            }
        }
    }

    static func runIntSpringBoard(_ mgr: laramgr, name: String,
                                  work: @escaping () -> Int,
                                  completion: @escaping (Int) -> Void) {
        bootstrap()
        guard mgr.rcready, let proc = mgr.sbProc else {
            Alertinator.shared.alert(title: L("RemoteCall Not Ready"),
                                     body: L("Initialize RemoteCall on SpringBoard first (Applying tab)."))
            completion(-1)
            return
        }
        mgr.logmsg("(ch) \(name)...")
        DispatchQueue.global(qos: .userInitiated).async {
            ch_remote_set_session(proc)
            let value = work()
            DispatchQueue.main.async {
                mgr.logmsg("(ch) \(name) -> \(value)")
                completion(value)
            }
        }
    }
}

struct CyanideHomeStatusBanner: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            Section {
                Text(L(text))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

struct CyanideHomeRunButton: View {
    let title: String
    let systemImage: String
    let disabled: Bool
    let running: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: systemImage)
                Text(L(title))
                Spacer()
                if running { ProgressView() }
            }
        }
        .disabled(disabled || running)
    }
}
