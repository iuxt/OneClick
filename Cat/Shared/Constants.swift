//
//  Constants.swift
//  Cat
//
//  Created by 李旭 on 2024/9/25.
//

import Foundation


public enum Constants {
    nonisolated static let HomedirPath = Utils.getRealHomeDir()
    /// The identifier for the settings window.
    static let settingsWindowID = "cat-settings"
    nonisolated static let templatesPath = "Cat/Templates"
    nonisolated static let protectedDirs = [
        HomedirPath + "/Desktop/",
        HomedirPath + "/Desktop/danger/",
        HomedirPath + "/Applications/",
        "/Applications/",
        "/System/",
        "/Library/",
        "/Users/",
        "/usr/",
        "/bin/",
        "/sbin/",
        "/var/"
    ]
    static let suitName = SharedAppGroup.identifier

}
