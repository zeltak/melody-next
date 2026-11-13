// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

enum MelodyTheme {
  static let background = Color(UIColor { trait in
    trait.userInterfaceStyle == .dark
      ? UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1)
      : UIColor(red: 0.925, green: 0.933, blue: 0.945, alpha: 1)
  })
  static let surface = Color(UIColor { trait in
    trait.userInterfaceStyle == .dark
      ? UIColor(red: 0.16, green: 0.17, blue: 0.19, alpha: 1)
      : UIColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1)
  })
  static let accent = Color(red: 0.12, green: 0.49, blue: 0.86)

  static func configure() {
    UICollectionView.appearance().backgroundColor = UIColor(background)
    UITableView.appearance().backgroundColor = UIColor(background)
    UITableViewCell.appearance().backgroundColor = UIColor(surface)
  }
}

struct MelodyBackground: ViewModifier {
  func body(content: Content) -> some View {
    content.scrollContentBackground(.hidden).background(MelodyTheme.background)
      .toolbarBackground(MelodyTheme.background, for: .navigationBar)
  }
}
