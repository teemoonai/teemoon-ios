//
//  AppTextSizeTests.swift
//  teemoonTests
//
//  Fixed design sizes scale like the nearest Dynamic Type text style.
//

import SwiftUI
import Testing
@testable import teemoon

@Suite("Fixed design sizes scale like the nearest text style")
struct ScaledTextTests {
    @Test func eachDesignSizeScalesWithTheStyleOfThatSize() {
        #expect(ScaledText.nearestStyle(to: 9) == .caption2)
        #expect(ScaledText.nearestStyle(to: 11) == .caption2)
        #expect(ScaledText.nearestStyle(to: 12) == .caption)
        #expect(ScaledText.nearestStyle(to: 13) == .footnote)
        #expect(ScaledText.nearestStyle(to: 13.5) == .footnote)
        #expect(ScaledText.nearestStyle(to: 14) == .footnote)
        #expect(ScaledText.nearestStyle(to: 15.5) == .subheadline)
        #expect(ScaledText.nearestStyle(to: 16) == .callout)
        #expect(ScaledText.nearestStyle(to: 17) == .body)
        #expect(ScaledText.nearestStyle(to: 20) == .title3)
        #expect(ScaledText.nearestStyle(to: 29) == .title)
        #expect(ScaledText.nearestStyle(to: 32) == .largeTitle)
    }

    @Test func linesHoldAtOrdinarySizesAndWrapAtAccessibilitySizes() {
        for size in DynamicTypeSize.allCases where !size.isAccessibilitySize {
            #expect(ScaledText.lineLimit(1, at: size) == 1)
            #expect(ScaledText.lineLimit(2, at: size) == 2)
        }
        for size in DynamicTypeSize.allCases where size.isAccessibilitySize {
            #expect(ScaledText.lineLimit(1, at: size) == 3)
            #expect(ScaledText.lineLimit(2, at: size) == 6)
        }
    }
}
