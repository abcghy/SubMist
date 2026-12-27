import Foundation
import SubMistCore
import Testing

@Test func appLanguageMapsLocaleAndAppleLanguagesOverrides() {
  #expect(AppLanguage.system.localeIdentifier == nil)
  #expect(AppLanguage.system.appleLanguagesOverride == nil)
  #expect(AppLanguage.english.localeIdentifier == "en")
  #expect(AppLanguage.english.appleLanguagesOverride == ["en"])
  #expect(AppLanguage.simplifiedChinese.localeIdentifier == "zh-Hans")
  #expect(AppLanguage.simplifiedChinese.appleLanguagesOverride == ["zh-Hans"])
  #expect(AppLanguage(rawValue: "system") == .system)
  #expect(AppLanguage(rawValue: "en") == .english)
  #expect(AppLanguage(rawValue: "zh-Hans") == .simplifiedChinese)
}

@Test func onboardingHasAtMostThreeOrderedSteps() {
  #expect(OnboardingStep.count == 3)
  #expect(OnboardingStep.welcome.displayNumber == 1)
  #expect(OnboardingStep.welcome.isFirst)
  #expect(!OnboardingStep.welcome.isLast)
  #expect(OnboardingStep.welcome.previous == nil)
  #expect(OnboardingStep.welcome.next == .drawArea)

  #expect(OnboardingStep.drawArea.displayNumber == 2)
  #expect(!OnboardingStep.drawArea.isFirst)
  #expect(!OnboardingStep.drawArea.isLast)
  #expect(OnboardingStep.drawArea.previous == .welcome)
  #expect(OnboardingStep.drawArea.next == .controls)

  #expect(OnboardingStep.controls.displayNumber == 3)
  #expect(!OnboardingStep.controls.isFirst)
  #expect(OnboardingStep.controls.isLast)
  #expect(OnboardingStep.controls.previous == .drawArea)
  #expect(OnboardingStep.controls.next == nil)
}
