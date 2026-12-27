//
//  PlayBuild.swift
//  teemoon
//
//  The "teemoon play" build: a separate, empty app for trying first run. Only the Play configuration defines
//  PLAY; never define it in Debug or Release (PlayBuildConfigTests).
//

enum PlayBuild {
    #if PLAY
    static let isPlay = true
    #else
    static let isPlay = false
    #endif

    /// Settings → "start over". Its code is behind `#if PLAY`; this only lets tests and views ask.
    static var offersStartOver: Bool { isPlay }
}
