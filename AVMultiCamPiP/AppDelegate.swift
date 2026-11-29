/*
See the LICENSE.txt file for this sample’s licensing information.

Abstract:
Implements the application delegate.
*/

import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
	// The app no longer owns a window here. UIKit creates it from the scene
	// configuration in Info.plist; see SceneDelegate below.
}

/*
Starting with iOS 26, UIKit reports a runtime issue for apps that do not adopt
the UIScene life cycle, and apps built with the iOS 27 SDK are terminated at
launch with an EXC_BREAKPOINT in
__UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption (TN3187).
This delegate exists so UIKit can hand the window to a scene. The storyboard
named in the scene manifest is loaded automatically, so no window setup is
needed here.
*/
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
	var window: UIWindow?
}
