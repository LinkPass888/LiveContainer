//
//  LCAppGridLayout.swift
//  LiveContainerSwiftUI
//
//  Shared metrics for the home-screen app grid: column clamping, icon
//  size, spacing and cell height. Kept identical to the previous
//  SwiftUI grid (phone icons 68/60/54/46pt for 3–6 columns, iPad
//  76/64pt) so the switch to UICollectionView does not change icon size.
//

import UIKit

enum LCAppGridLayout {
    static let horizontalInset: CGFloat = 20
    static let topPadding: CGFloat = 12
    static let rowSpacing: CGFloat = 20
    /// Icon + 6pt gap + two-line name area (30pt).
    static let captionAndSpacing: CGFloat = 36
    static let hiddenSectionTopPadding: CGFloat = 24
    static let hiddenHeaderHeight: CGFloat = 40
    static let defaultColumns = SharedModel.isPhone ? 4 : 6

    static func clampedColumns(_ columns: Int) -> Int {
        let maxColumns = SharedModel.isPhone ? 6 : 10
        return min(max(columns, 3), maxColumns)
    }

    static func columnSpacing(columns: Int) -> CGFloat {
        SharedModel.isPhone
            ? (columns >= 6 ? 10 : (columns == 5 ? 12 : 16))
            : 20
    }

    static func iconSide(columns: Int) -> CGFloat {
        if SharedModel.isPhone {
            switch columns {
            case 3: return 68
            case 5: return 54
            case 6: return 46
            default: return 60
            }
        }
        return columns >= 9 ? 64 : 76
    }

    static func cellHeight(columns: Int) -> CGFloat {
        iconSide(columns: columns) + captionAndSpacing
    }
}
