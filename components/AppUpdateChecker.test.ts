import { isVersionOutdated } from "./AppUpdateChecker";

export function runVersionComparisonTests(): boolean {
  const testCases = [
    { current: "1.0.9", minimum: "1.0.10", expected: true },
    { current: "1.0.10", minimum: "1.0.9", expected: false },
    { current: "1.0.41", minimum: "1.0.42", expected: true },
    { current: "1.0.42", minimum: "1.0.41", expected: false },
    { current: "1.0.41-rc54", minimum: "1.0.41", expected: true },
    { current: "1.0.41", minimum: "1.0.41-rc54", expected: false },
    { current: "invalid-version", minimum: "1.0.0", expected: false },
    { current: "1.0.0", minimum: "invalid-minimum", expected: false },
  ];

  for (const tc of testCases) {
    const result = isVersionOutdated(tc.current, tc.minimum);
    if (result !== tc.expected) {
      console.error(`Version comparison test failed for current=${tc.current}, minimum=${tc.minimum}: expected ${tc.expected}, got ${result}`);
      return false;
    }
  }
  console.log("All automated version comparison test cases passed successfully.");
  return true;
}

// Execute test suite in testing context
if (typeof window === "undefined") {
  runVersionComparisonTests();
}
