/*
See the LICENSE.txt file for this sample’s licensing information.

Abstract:
Implements the view controller for the camera interface.
*/

import UIKit
import AVFoundation
import Photos

class ViewController: UIViewController, AVCaptureAudioDataOutputSampleBufferDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
	
	// MARK: View Controller Life Cycle
	
	override func viewDidLoad() {
		super.viewDidLoad()
		
		// print() output is block-buffered through pipes (e.g. devicectl --console); make it line-buffered
		setvbuf(stdout, nil, _IOLBF, 0)
		
		// Allow users to double tap to switch between the front and back cameras being in a PiP
		let togglePiPDoubleTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(togglePiP))
		togglePiPDoubleTapGestureRecognizer.numberOfTapsRequired = 2
		view.addGestureRecognizer(togglePiPDoubleTapGestureRecognizer)
		
		// Disable UI. Enable the UI later, if and only if the session starts running.
		recordButton.isEnabled = false
		resolutionControl.isEnabled = false
		
		// Add the resolution control on top of the video previews
		view.addSubview(resolutionControl)
		NSLayoutConstraint.activate([
			resolutionControl.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
			resolutionControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)
		])
		
		// Recording HUD: the duration replaces the resolution control while recording,
		// and the pause button sits beside the shutter (Voice Memos-style pairing).
		view.addSubview(durationView)
		view.addSubview(pauseButton)
		NSLayoutConstraint.activate([
			durationView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
			durationView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
			durationView.heightAnchor.constraint(equalToConstant: 34),
			pauseButton.widthAnchor.constraint(equalToConstant: 64),
			pauseButton.heightAnchor.constraint(equalToConstant: 64),
			pauseButton.trailingAnchor.constraint(equalTo: recordButton.leadingAnchor, constant: -28),
			pauseButton.centerYAnchor.constraint(equalTo: recordButton.centerYAnchor)
		])
		
		// Keep the storyboard's centering constraint so the pause + stop pair can be
		// centered as a group while recording.
		recordButtonCenterXConstraint = view.constraints.first { constraint in
			let firstMatches = (constraint.firstItem as? UIView) === recordButton && constraint.firstAttribute == .centerX
			let secondMatches = (constraint.secondItem as? UIView) === recordButton && constraint.secondAttribute == .centerX
			return firstMatches || secondMatches
		}
		
		// Set up the back and front video preview views.
		backCameraVideoPreviewView.videoPreviewLayer.setSessionWithNoConnection(session)
		frontCameraVideoPreviewView.videoPreviewLayer.setSessionWithNoConnection(session)
		
		// Store the back and front video preview layers so we can connect them to their inputs
		backCameraVideoPreviewLayer = backCameraVideoPreviewView.videoPreviewLayer
		frontCameraVideoPreviewLayer = frontCameraVideoPreviewView.videoPreviewLayer
		
		UIDevice.current.beginGeneratingDeviceOrientationNotifications()
		
		/*
		Configure the capture session.
		In general it is not safe to mutate an AVCaptureSession or any of its
		inputs, outputs, or connections from multiple threads at the same time.
		
		Don't do this on the main queue, because AVCaptureMultiCamSession.startRunning()
		is a blocking call, which can take a long time. Dispatch session setup
		to the sessionQueue so as not to block the main queue, which keeps the UI responsive.
		*/
		sessionQueue.async {
			self.checkAuthorizationAndConfigure()
		}
		
		// Keep the screen awake
		UIApplication.shared.isIdleTimerDisabled = true
		
		// The PiP preview is draggable, but it must never cover the recording
		// controls. See "PiP Preview Positioning" below.
		installPiPPanGesture()
		bringControlsToFront()
	}
	
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		
		// Auto Layout has now resolved the preview frames. On first layout (and
		// after any size change) place the PiP clear of the bottom control band.
		if lastLayoutSize != view.bounds.size {
			lastLayoutSize = view.bounds.size
			hasAppliedInitialPiPPosition = false
		}
		guard !hasAppliedInitialPiPPosition else { return }
		applyDefaultPiPPosition(animated: false)
		hasAppliedInitialPiPPosition = true
		bringControlsToFront()
	}
	
	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		
		sessionQueue.async {
			switch self.setupResult {
			case .success:
				// Only setup observers and start the session running if setup succeeded.
				self.addObservers()
				self.session.startRunning()
				self.isSessionRunning = self.session.isRunning
				print("Session running: \(self.isSessionRunning)")
				
			case .notAuthorized:
				DispatchQueue.main.async {
					let message = "没有相机访问权限，请在设置中开启"
					let actions = [
						UIAlertAction(title: "好", style: .cancel, handler: nil),
						UIAlertAction(title: "设置", style: .`default`, handler: { _ in
							if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
								UIApplication.shared.open(settingsURL, options: [:], completionHandler: nil)
							}
						})]
					
					self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				}
				
			case .configurationFailed:
				DispatchQueue.main.async {
					let message = "无法启动摄像头"
					let actions = [UIAlertAction(title: "好", style: .cancel, handler: nil)]
					
					self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				}
				
			case .multiCamNotSupported:
				DispatchQueue.main.async {
					let message = "此设备不支持前后摄像头同时录制"
					let actions = [UIAlertAction(title: "好", style: .cancel, handler: nil)]
					
					self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				}
			}
		}
	}
	
	override func viewWillDisappear(_ animated: Bool) {
		sessionQueue.async {
			if self.setupResult == .success {
				self.session.stopRunning()
				self.isSessionRunning = self.session.isRunning
				self.removeObservers()
			}
		}
		
		super.viewWillDisappear(animated)
	}
	
	@objc // Expose to Objective-C for use with #selector()
	private func didEnterBackground(notification: NSNotification) {
		// The cameras are unavailable in the background, so finish the recording instead of leaving a gap in the movies
		stopRecordingIfNecessary()
	}
	
	// MARK: KVO and Notifications
	
	private var sessionRunningContext = 0
	
	private var keyValueObservations = [NSKeyValueObservation]()
	
	private func addObservers() {
		let keyValueObservation = session.observe(\.isRunning, options: .new) { _, change in
			guard let isSessionRunning = change.newValue else { return }
			
			DispatchQueue.main.async {
				self.recordButton.isEnabled = isSessionRunning
				self.resolutionControl.isEnabled = isSessionRunning && !self.isRecording
			}
		}
		keyValueObservations.append(keyValueObservation)
		
		let systemPressureStateObservation = observe(\.self.backCameraDeviceInput?.device.systemPressureState, options: .new) { _, change in
			guard let systemPressureState = change.newValue as? AVCaptureDevice.SystemPressureState else { return }
			self.setRecommendedFrameRateRangeForPressureState(systemPressureState)
		}
		keyValueObservations.append(systemPressureStateObservation)
		
		NotificationCenter.default.addObserver(self,
											   selector: #selector(didEnterBackground),
											   name: UIApplication.didEnterBackgroundNotification,
											   object: nil)
		
		NotificationCenter.default.addObserver(self,
											   selector: #selector(sessionRuntimeError),
											   name: .AVCaptureSessionRuntimeError,
											   object: session)
		
		// A session can run only when the app is full screen. It will be interrupted in a multi-app layout.
		// Add observers to handle these session interruptions and inform the user.
		// See AVCaptureSessionWasInterruptedNotification for other interruption reasons.
		
		NotificationCenter.default.addObserver(self,
											   selector: #selector(sessionWasInterrupted),
											   name: .AVCaptureSessionWasInterrupted,
											   object: session)
		
		NotificationCenter.default.addObserver(self,
											   selector: #selector(sessionInterruptionEnded),
											   name: .AVCaptureSessionInterruptionEnded,
											   object: session)
	}
	
	private func removeObservers() {
		for keyValueObservation in keyValueObservations {
			keyValueObservation.invalidate()
		}
		
		keyValueObservations.removeAll()
	}
	
	// MARK: Video Preview PiP Management
	
	private var pipDevicePosition: AVCaptureDevice.Position = .front
	
	@IBOutlet private var frontCameraPiPConstraints: [NSLayoutConstraint]!
	
	@IBOutlet private var backCameraPiPConstraints: [NSLayoutConstraint]!
	
	@objc // Expose to Objective-C for use with #selector()
	private func togglePiP() {
		// The PiP offset is purely presentational. Reset it before swapping the
		// constraint sets so the new PiP starts from its storyboard position.
		frontCameraVideoPreviewView.transform = .identity
		backCameraVideoPreviewView.transform = .identity
		pipTranslation = .zero
		hasAppliedInitialPiPPosition = false
		
		// Disable animations so the views move immediately
		CATransaction.begin()
		UIView.setAnimationsEnabled(false)
		CATransaction.setDisableActions(true)
		
		if pipDevicePosition == .front {
			NSLayoutConstraint.deactivate(frontCameraPiPConstraints)
			NSLayoutConstraint.activate(backCameraPiPConstraints)
			view.sendSubviewToBack(frontCameraVideoPreviewView)
			pipDevicePosition = .back
		} else {
			NSLayoutConstraint.deactivate(backCameraPiPConstraints)
			NSLayoutConstraint.activate(frontCameraPiPConstraints)
			view.sendSubviewToBack(backCameraVideoPreviewView)
			pipDevicePosition = .front
		}
		
		CATransaction.commit()
		UIView.setAnimationsEnabled(true)
		CATransaction.setDisableActions(false)
		
		installPiPPanGesture()
		view.layoutIfNeeded()
		applyDefaultPiPPosition(animated: false)
		hasAppliedInitialPiPPosition = true
		bringControlsToFront()
	}
	
	// MARK: - PiP Preview Positioning (display only)
	
	/*
	IMPORTANT: Everything in this section only changes UIView geometry (a
	translation transform on the small preview view). It never touches the
	AVCaptureSession, any AVCaptureConnection, AVCaptureVideoDataOutput,
	videoSettings, or the CMSampleBuffers handed to MovieRecorder.
	
	Recording comes from the two AVCaptureVideoDataOutputs via
	captureOutput(_:didOutput:from:); the preview layers are separate
	AVCaptureConnections used only for on-screen display. Therefore dragging,
	swapping or repositioning the PiP cannot change the content, composition or
	dimensions of either saved movie.
	*/
	
	/// The preview currently shown as the small picture-in-picture view.
	private var pipPreviewView: PreviewView {
		pipDevicePosition == .front ? frontCameraVideoPreviewView : backCameraVideoPreviewView
	}
	
	/// The full-screen preview whose frame defines where the PiP may move.
	private var fullscreenPreviewView: PreviewView {
		pipDevicePosition == .front ? backCameraVideoPreviewView : frontCameraVideoPreviewView
	}
	
	/// Current display-only offset of the PiP view.
	private var pipTranslation: CGPoint = .zero
	
	/// Offset captured when a drag begins, so the gesture stays relative.
	private var panStartTranslation: CGPoint = .zero
	
	private var hasAppliedInitialPiPPosition = false
	private var lastLayoutSize: CGSize = .zero
	
	private let pipEdgeInset: CGFloat = 12
	private let pipControlSpacing: CGFloat = 16
	private let topControlsBandHeight: CGFloat = 56
	private let bottomControlsBandHeight: CGFloat = 116
	
	private lazy var pipPanGesture: UIPanGestureRecognizer = {
		let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePiPPan(_:)))
		pan.maximumNumberOfTouches = 1
		return pan
	}()
	
	/// Attach the drag gesture only to whichever preview is currently the PiP.
	/// The full-screen preview keeps no gesture so the double-tap swap still works.
	private func installPiPPanGesture() {
		let target = pipPreviewView
		if pipPanGesture.view !== target {
			pipPanGesture.view?.removeGestureRecognizer(pipPanGesture)
			target.addGestureRecognizer(pipPanGesture)
		}
		target.isUserInteractionEnabled = true
	}
	
	/// Keep every control above both previews so the shutter and pause button
	/// stay visible and tappable even if the PiP is dragged near the bottom.
	private func bringControlsToFront() {
		view.bringSubviewToFront(recordButton)
		view.bringSubviewToFront(resolutionControl)
		view.bringSubviewToFront(durationView)
		view.bringSubviewToFront(pauseButton)
		view.bringSubviewToFront(cameraUnavailableLabel)
		view.bringSubviewToFront(resumeButton)
	}
	
	@objc private func handlePiPPan(_ gesture: UIPanGestureRecognizer) {
		guard gesture.view === pipPreviewView else { return }
		
		switch gesture.state {
		case .began:
			panStartTranslation = pipTranslation
		case .changed:
			let movement = gesture.translation(in: view)
			let proposed = CGPoint(x: panStartTranslation.x + movement.x,
								   y: panStartTranslation.y + movement.y)
			applyPiPTranslation(clampPiPTranslation(proposed), animated: false)
		case .ended, .cancelled:
			applyPiPTranslation(clampPiPTranslation(pipTranslation), animated: true)
		default:
			break
		}
	}
	
	/// The PiP frame with no translation applied. `center` is not affected by
	/// `transform`, so this stays stable while the view is being dragged.
	private var identityPiPFrame: CGRect {
		let pip = pipPreviewView
		let size = pip.bounds.size
		return CGRect(x: pip.center.x - size.width / 2,
					  y: pip.center.y - size.height / 2,
					  width: size.width,
					  height: size.height)
	}
	
	/// Allowed range for the PiP's top-left corner, in the root view's coordinates.
	/// The vertical range excludes the top HUD band and the bottom control band;
	/// those bands are derived from the full-screen preview's frame rather than
	/// the buttons' animated positions, so starting a recording never makes the
	/// PiP jump around.
	private func allowedPiPOriginBounds() -> CGRect {
		let container = fullscreenPreviewView.frame
		let base = identityPiPFrame
		let minX = container.minX + pipEdgeInset
		let maxX = container.maxX - pipEdgeInset - base.width
		let minY = container.minY + topControlsBandHeight + pipControlSpacing
		let maxY = container.maxY - bottomControlsBandHeight - pipControlSpacing - base.height
		return CGRect(x: minX,
					  y: minY,
					  width: max(0, maxX - minX),
					  height: max(0, maxY - minY))
	}
	
	private func clampPiPTranslation(_ translation: CGPoint) -> CGPoint {
		let base = identityPiPFrame
		let allowed = allowedPiPOriginBounds()
		
		let minTX = allowed.minX - base.minX
		let maxTX = allowed.maxX - base.minX
		let minTY = allowed.minY - base.minY
		let maxTY = allowed.maxY - base.minY
		
		func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
			guard lower <= upper else { return (lower + upper) / 2 }
			return min(max(value, lower), upper)
		}
		
		return CGPoint(x: clamp(translation.x, minTX, maxTX),
					   y: clamp(translation.y, minTY, maxTY))
	}
	
	private func applyPiPTranslation(_ translation: CGPoint, animated: Bool) {
		pipTranslation = translation
		let transform = CGAffineTransform(translationX: translation.x, y: translation.y)
		let pip = pipPreviewView
		if animated {
			UIView.animate(withDuration: 0.22, delay: 0,
						   options: [.allowUserInteraction, .beginFromCurrentState]) {
				pip.transform = transform
			}
		} else {
			pip.transform = transform
		}
	}
	
	/// Default spot: bottom-right of the full-screen preview, lifted just above
	/// the control band so the shutter and pause button are never covered.
	private func applyDefaultPiPPosition(animated: Bool) {
		let base = identityPiPFrame
		let allowed = allowedPiPOriginBounds()
		let desired = CGPoint(x: allowed.maxX - base.minX,
							  y: allowed.maxY - base.minY)
		applyPiPTranslation(clampPiPTranslation(desired), animated: animated)
	}
	
	// MARK: Capture Session Management
	
	@IBOutlet private var resumeButton: UIButton!
	
	@IBOutlet private var cameraUnavailableLabel: UILabel!
	
	private enum SessionSetupResult {
		case success
		case notAuthorized
		case configurationFailed
		case multiCamNotSupported
	}
	
	private let session = AVCaptureMultiCamSession()
	
	private var isSessionRunning = false
	
	private let sessionQueue = DispatchQueue(label: "session queue") // Communicate with the session and other session objects on this queue.
	
	private let dataOutputQueue = DispatchQueue(label: "data output queue")
	
	private var setupResult: SessionSetupResult = .success
	
	@objc dynamic private(set) var backCameraDeviceInput: AVCaptureDeviceInput?
	
	private let backCameraVideoDataOutput = AVCaptureVideoDataOutput()
	
	@IBOutlet private var backCameraVideoPreviewView: PreviewView!
	
	private weak var backCameraVideoPreviewLayer: AVCaptureVideoPreviewLayer?
	
	private var frontCameraDeviceInput: AVCaptureDeviceInput?
	
	private let frontCameraVideoDataOutput = AVCaptureVideoDataOutput()
	
	@IBOutlet private var frontCameraVideoPreviewView: PreviewView!
	
	private weak var frontCameraVideoPreviewLayer: AVCaptureVideoPreviewLayer?
	
	private var microphoneDeviceInput: AVCaptureDeviceInput?
	
	private let microphoneAudioDataOutput = AVCaptureAudioDataOutput()
	
	/*
	Denied camera access leaves the session "successfully" configured but delivering no frames, which reads as a
	black screen. Resolve the camera permission explicitly before configuring, and ask for the microphone along
	the way so recording doesn't turn out silent later.
	*/
	private func checkAuthorizationAndConfigure() {
		switch AVCaptureDevice.authorizationStatus(for: .video) {
		case .authorized:
			if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
				AVCaptureDevice.requestAccess(for: .audio) { _ in }
			}
			finishAuthorizationAndConfigure()
			
		case .notDetermined:
			AVCaptureDevice.requestAccess(for: .video) { videoGranted in
				guard videoGranted else {
					self.sessionQueue.async { self.setupResult = .notAuthorized }
					return
				}
				
				AVCaptureDevice.requestAccess(for: .audio) { _ in
					self.sessionQueue.async { self.finishAuthorizationAndConfigure() }
				}
			}
			
		default:
			setupResult = .notAuthorized
		}
	}
	
	// Must be called on the session queue
	private func finishAuthorizationAndConfigure() {
		configureSession()
		
		if setupResult == .success && storedRecordingQuality != .hd720p {
			/*
			Both cameras start at 720p, which always fits in the session's hardware budget. Switch to the
			resolution the user picked previously, falling back to 720p if it exceeds the budget.
			*/
			setRecordingQuality(storedRecordingQuality)
			
			DispatchQueue.main.async {
				self.updateResolutionControlWithRecordingQuality()
			}
		}
	}
	
	// Must be called on the session queue
	private func configureSession() {
		guard setupResult == .success else { return }
		
		guard AVCaptureMultiCamSession.isMultiCamSupported else {
			print("MultiCam not supported on this device")
			setupResult = .multiCamNotSupported
			return
		}
		
		// When using AVCaptureMultiCamSession, it is best to manually add connections from AVCaptureInputs to AVCaptureOutputs
		session.beginConfiguration()
		defer {
			session.commitConfiguration()
			if setupResult == .success {
				checkSystemCost()
				print("Session configured: hardwareCost=\(session.hardwareCost), systemPressureCost=\(session.systemPressureCost)")
			}
		}

		guard configureBackCamera() else {
			setupResult = .configurationFailed
			return
		}
		
		guard configureFrontCamera() else {
			setupResult = .configurationFailed
			return
		}
		
		guard configureMicrophone() else {
			setupResult = .configurationFailed
			return
		}
	}
	
	private func configureBackCamera() -> Bool {
		session.beginConfiguration()
		defer {
			session.commitConfiguration()
		}
		
		// Find the back camera
		guard let backCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
			print("Could not find the back camera")
			return false
		}
		
		// Add the back camera input to the session
		do {
			backCameraDeviceInput = try AVCaptureDeviceInput(device: backCamera)
			
			guard let backCameraDeviceInput = backCameraDeviceInput,
				session.canAddInput(backCameraDeviceInput) else {
				print("Could not add back camera device input")
				return false
			}
			session.addInputWithNoConnections(backCameraDeviceInput)
		} catch {
			print("Could not create back camera device input: \(error)")
			return false
		}
		
		// Start at 720p at 30 fps, which always fits in the multi-cam session's hardware budget
		if !setCaptureFormat(backCamera, to: .hd720p) {
			print("Using the default capture format for the back camera")
		}
		
		// Find the back camera device input's video port
		guard let backCameraDeviceInput = backCameraDeviceInput,
			let backCameraVideoPort = backCameraDeviceInput.ports(for: .video,
																  sourceDeviceType: backCamera.deviceType,
																  sourceDevicePosition: backCamera.position).first else {
																	print("Could not find the back camera device input's video port")
																	return false
		}
		
		// Add the back camera video data output
		guard session.canAddOutput(backCameraVideoDataOutput) else {
			print("Could not add the back camera video data output")
			return false
		}
		session.addOutputWithNoConnections(backCameraVideoDataOutput)
		backCameraVideoDataOutput.videoSettings = preferredVideoSettings(for: backCameraVideoDataOutput)
		
		backCameraVideoDataOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
		
		// Connect the back camera device input to the back camera video data output
		let backCameraVideoDataOutputConnection = AVCaptureConnection(inputPorts: [backCameraVideoPort], output: backCameraVideoDataOutput)
		guard session.canAddConnection(backCameraVideoDataOutputConnection) else {
			print("Could not add a connection to the back camera video data output")
			return false
		}
		session.addConnection(backCameraVideoDataOutputConnection)
		backCameraVideoDataOutputConnection.videoOrientation = .portrait

		// Connect the back camera device input to the back camera video preview layer
		guard let backCameraVideoPreviewLayer = backCameraVideoPreviewLayer else {
			return false
		}
		let backCameraVideoPreviewLayerConnection = AVCaptureConnection(inputPort: backCameraVideoPort, videoPreviewLayer: backCameraVideoPreviewLayer)
		guard session.canAddConnection(backCameraVideoPreviewLayerConnection) else {
			print("Could not add a connection to the back camera video preview layer")
			return false
		}
		session.addConnection(backCameraVideoPreviewLayerConnection)
		
		return true
	}
	
	private func configureFrontCamera() -> Bool {
		session.beginConfiguration()
		defer {
			session.commitConfiguration()
		}
		
		// Find the front camera
		guard let frontCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
			print("Could not find the front camera")
			return false
		}
		
		// Add the front camera input to the session
		do {
			frontCameraDeviceInput = try AVCaptureDeviceInput(device: frontCamera)
			
			guard let frontCameraDeviceInput = frontCameraDeviceInput,
				session.canAddInput(frontCameraDeviceInput) else {
				print("Could not add front camera device input")
				return false
			}
			session.addInputWithNoConnections(frontCameraDeviceInput)
		} catch {
			print("Could not create front camera device input: \(error)")
			return false
		}
		
		// Start at 720p at 30 fps, which always fits in the multi-cam session's hardware budget
		if !setCaptureFormat(frontCamera, to: .hd720p) {
			print("Using the default capture format for the front camera")
		}
		
		// Find the front camera device input's video port
		guard let frontCameraDeviceInput = frontCameraDeviceInput,
			let frontCameraVideoPort = frontCameraDeviceInput.ports(for: .video,
																	sourceDeviceType: frontCamera.deviceType,
																	sourceDevicePosition: frontCamera.position).first else {
																		print("Could not find the front camera device input's video port")
																		return false
		}
		
		// Add the front camera video data output
		guard session.canAddOutput(frontCameraVideoDataOutput) else {
			print("Could not add the front camera video data output")
			return false
		}
		session.addOutputWithNoConnections(frontCameraVideoDataOutput)
		frontCameraVideoDataOutput.videoSettings = preferredVideoSettings(for: frontCameraVideoDataOutput)
		
		frontCameraVideoDataOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
		
		// Connect the front camera device input to the front camera video data output
		let frontCameraVideoDataOutputConnection = AVCaptureConnection(inputPorts: [frontCameraVideoPort], output: frontCameraVideoDataOutput)
		guard session.canAddConnection(frontCameraVideoDataOutputConnection) else {
			print("Could not add a connection to the front camera video data output")
			return false
		}
		session.addConnection(frontCameraVideoDataOutputConnection)
		frontCameraVideoDataOutputConnection.videoOrientation = .portrait
		frontCameraVideoDataOutputConnection.automaticallyAdjustsVideoMirroring = false
		frontCameraVideoDataOutputConnection.isVideoMirrored = true

		// Connect the front camera device input to the front camera video preview layer
		guard let frontCameraVideoPreviewLayer = frontCameraVideoPreviewLayer else {
			return false
		}
		let frontCameraVideoPreviewLayerConnection = AVCaptureConnection(inputPort: frontCameraVideoPort, videoPreviewLayer: frontCameraVideoPreviewLayer)
		guard session.canAddConnection(frontCameraVideoPreviewLayerConnection) else {
			print("Could not add a connection to the front camera video preview layer")
			return false
		}
		session.addConnection(frontCameraVideoPreviewLayerConnection)
		frontCameraVideoPreviewLayerConnection.automaticallyAdjustsVideoMirroring = false
		frontCameraVideoPreviewLayerConnection.isVideoMirrored = true
		
		return true
	}
	
	private func configureMicrophone() -> Bool {
		session.beginConfiguration()
		defer {
			session.commitConfiguration()
		}
		
		// Find the microphone
		guard let microphone = AVCaptureDevice.default(for: .audio) else {
			print("Could not find the microphone")
			return false
		}
		
		// Add the microphone input to the session
		do {
			microphoneDeviceInput = try AVCaptureDeviceInput(device: microphone)
			
			guard let microphoneDeviceInput = microphoneDeviceInput,
				session.canAddInput(microphoneDeviceInput) else {
				print("Could not add microphone device input")
				return false
			}
			session.addInputWithNoConnections(microphoneDeviceInput)
		} catch {
			print("Could not create microphone input: \(error)")
			return false
		}
		
		/*
		Find the audio device input's audio port, preferring the microphone that faces the back camera so that
		the recording picks up what the back camera sees.
		*/
		guard let microphoneDeviceInput = microphoneDeviceInput else {
			return false
		}
		let microphonePorts = microphoneDeviceInput.ports(for: .audio,
														  sourceDeviceType: microphone.deviceType,
														  sourceDevicePosition: .back) +
			microphoneDeviceInput.ports(for: .audio,
										sourceDeviceType: microphone.deviceType,
										sourceDevicePosition: .front)
		guard let microphonePort = microphonePorts.first else {
			print("Could not find the audio device input's audio port")
			return false
		}
		
		// Add the microphone audio data output
		guard session.canAddOutput(microphoneAudioDataOutput) else {
			print("Could not add the microphone audio data output")
			return false
		}
		session.addOutputWithNoConnections(microphoneAudioDataOutput)
		microphoneAudioDataOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
		
		// Connect the microphone port to the audio data output
		let microphoneAudioDataOutputConnection = AVCaptureConnection(inputPorts: [microphonePort], output: microphoneAudioDataOutput)
		guard session.canAddConnection(microphoneAudioDataOutputConnection) else {
			print("Could not add a connection to the microphone audio data output")
			return false
		}
		session.addConnection(microphoneAudioDataOutputConnection)
		
		return true
	}
	
	/*
	Preferences the 420f pixel format, which uses half the memory of BGRA and can be compressed without a conversion.
	Falls back to the BGRA variants, preferring the compressed ones to reduce the session's memory bandwidth.
	*/
	private func preferredVideoSettings(for videoDataOutput: AVCaptureVideoDataOutput) -> [String: Any] {
		let availablePixelFormatTypes = videoDataOutput.availableVideoPixelFormatTypes
		let pixelFormatType: OSType
		
		if availablePixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
			pixelFormatType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
		} else if availablePixelFormatTypes.contains(kCVPixelFormatType_Lossy_32BGRA) {
			pixelFormatType = kCVPixelFormatType_Lossy_32BGRA
		} else if availablePixelFormatTypes.contains(kCVPixelFormatType_Lossless_32BGRA) {
			pixelFormatType = kCVPixelFormatType_Lossless_32BGRA
		} else {
			pixelFormatType = kCVPixelFormatType_32BGRA
		}
		
		return [kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormatType)]
	}
	
	@objc // Expose to Objective-C for use with #selector()
	private func sessionWasInterrupted(notification: NSNotification) {
		// Finish the recording so the movies don't end up with a gap
		stopRecordingIfNecessary()
		
		// In iOS 9 and later, the userInfo dictionary contains information on why the session was interrupted.
		if let userInfoValue = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as AnyObject?,
			let reasonIntegerValue = userInfoValue.integerValue,
			let reason = AVCaptureSession.InterruptionReason(rawValue: reasonIntegerValue) {
			print("Capture session was interrupted (\(reason))")
			
			if reason == .videoDeviceInUseByAnotherClient {
				// Simply fade-in a button to enable the user to try to resume the session running.
				resumeButton.isHidden = false
				resumeButton.alpha = 0.0
				UIView.animate(withDuration: 0.25) {
					self.resumeButton.alpha = 1.0
				}
			} else if reason == .videoDeviceNotAvailableWithMultipleForegroundApps {
				// Simply fade-in a label to inform the user that the camera is unavailable.
				cameraUnavailableLabel.isHidden = false
				cameraUnavailableLabel.alpha = 0.0
				UIView.animate(withDuration: 0.25) {
					self.cameraUnavailableLabel.alpha = 1.0
				}
			}
		}
	}
	
	@objc // Expose to Objective-C for use with #selector()
	private func sessionInterruptionEnded(notification: NSNotification) {
		if !resumeButton.isHidden {
			UIView.animate(withDuration: 0.25,
						   animations: {
				self.resumeButton.alpha = 0
			}, completion: { _ in
				self.resumeButton.isHidden = true
			})
		}
		if !cameraUnavailableLabel.isHidden {
			UIView.animate(withDuration: 0.25,
						   animations: {
				self.cameraUnavailableLabel.alpha = 0
			}, completion: { _ in
				self.cameraUnavailableLabel.isHidden = true
			})
		}
	}
	
	@objc // Expose to Objective-C for use with #selector()
	private func sessionRuntimeError(notification: NSNotification) {
		guard let errorValue = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError else {
			return
		}
		
		let error = AVError(_nsError: errorValue)
		print("Capture session runtime error: \(error)")
		
		// Finish the recording since no more sample buffers arrive until the session runs again
		stopRecordingIfNecessary()
		
		/*
		Automatically try to restart the session running if media services were
		reset and the last start running succeeded. Otherwise, enable the user
		to try to resume the session running.
		*/
		if error.code == .mediaServicesWereReset {
			sessionQueue.async {
				if self.isSessionRunning {
					self.session.startRunning()
					self.isSessionRunning = self.session.isRunning
				} else {
					DispatchQueue.main.async {
						self.resumeButton.isHidden = false
					}
				}
			}
		} else {
			resumeButton.isHidden = false
		}
	}
	
	@IBAction private func resumeInterruptedSession(_ sender: UIButton) {
		sessionQueue.async {
			/*
			The session might fail to start running. A failure to start the session running will be communicated via
			a session runtime error notification. To avoid repeatedly failing to start the session
			running, we only try to restart the session running in the session runtime error handler
			if we aren't trying to resume the session running.
			*/
			self.session.startRunning()
			self.isSessionRunning = self.session.isRunning
			if !self.session.isRunning {
				DispatchQueue.main.async {
					let message = "无法恢复摄像头"
					let actions = [
						UIAlertAction(title: "好", style: .cancel,
									  handler: nil)]
					self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				}
			} else {
				DispatchQueue.main.async {
					self.resumeButton.isHidden = true
				}
			}
		}
	}
	
	func alert(title: String, message: String, actions: [UIAlertAction]) {
		let alertController = UIAlertController(title: title,
												message: message,
												preferredStyle: .alert)
		
		actions.forEach {
			alertController.addAction($0)
		}
		
		self.present(alertController, animated: true, completion: nil)
	}
	
	/// A lightweight, non-blocking HUD shown after the movies land in the photo library.
	/// It sits just above the shutter so it stays in the user's field of view without
	/// covering the previews, and replaces any earlier HUD instead of stacking.
	private func showSaveToast(_ message: String) {
		view.viewWithTag(SaveToastView.viewTag)?.removeFromSuperview()
		
		let toast = SaveToastView(message: message)
		toast.translatesAutoresizingMaskIntoConstraints = false
		toast.alpha = 0
		view.addSubview(toast)
		
		NSLayoutConstraint.activate([
			toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			toast.bottomAnchor.constraint(equalTo: recordButton.topAnchor, constant: -18),
			toast.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
			toast.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
		])
		
		view.layoutIfNeeded()
		toast.transform = CGAffineTransform(translationX: 0, y: 10).scaledBy(x: 0.96, y: 0.96)
		
		UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8,
					   initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
			toast.alpha = 1
			toast.transform = .identity
		}
		
		UIView.animate(withDuration: 0.28, delay: 2.2, options: [.allowUserInteraction]) {
			toast.alpha = 0
			toast.transform = CGAffineTransform(translationX: 0, y: -6)
		} completion: { _ in
			toast.removeFromSuperview()
		}
		
		UINotificationFeedbackGenerator().notificationOccurred(.success)
	}
	
	// MARK: Recording Quality
	
	/// A resolution both cameras record at. Both cameras always fit in the multi-cam session's hardware budget at 720p.
	private enum RecordingQuality: Int, CaseIterable {
		case hd720p
		case fullHD1080p
		
		var title: String {
			switch self {
			case .hd720p: return "720p"
			case .fullHD1080p: return "1080p"
			}
		}
		
		/// Width of the matching capture format. The connection rotates its frames to portrait, swapping the dimensions
		var width: Int32 {
			switch self {
			case .hd720p: return 1280
			case .fullHD1080p: return 1920
			}
		}
		
		/// Average bit rate of each recorded movie
		var bitRate: Int {
			switch self {
			case .hd720p: return 3_000_000
			case .fullHD1080p: return 6_000_000
			}
		}
	}
	
	private static let recordingQualityDefaultsKey = "RecordingQuality"
	
	private var storedRecordingQuality: RecordingQuality {
		RecordingQuality(rawValue: UserDefaults.standard.integer(forKey: ViewController.recordingQualityDefaultsKey)) ?? .hd720p
	}
	
	private lazy var resolutionControl: UISegmentedControl = {
		let resolutionControl = UISegmentedControl(items: RecordingQuality.allCases.map { $0.title })
		resolutionControl.backgroundColor = UIColor.black.withAlphaComponent(0.3)
		resolutionControl.selectedSegmentIndex = self.storedRecordingQuality.rawValue
		resolutionControl.addTarget(self, action: #selector(ViewController.resolutionControlValueChanged(_:)), for: .valueChanged)
		resolutionControl.translatesAutoresizingMaskIntoConstraints = false
		return resolutionControl
	}()
	
	@objc // Expose to Objective-C for use with #selector()
	private func resolutionControlValueChanged(_ resolutionControl: UISegmentedControl) {
		resolutionControl.isEnabled = false
		
		let quality = RecordingQuality(rawValue: resolutionControl.selectedSegmentIndex) ?? .hd720p
		sessionQueue.async {
			let didApply = self.setRecordingQuality(quality)
			
			DispatchQueue.main.async {
				self.updateResolutionControlWithRecordingQuality()
				self.updateRecordButtonWithRecordingState(self.isRecording)
				
				if !didApply {
					let message = "此机型无法同时以 \(quality.title) 运行前后摄像头，已退回 720p"
					let actions = [UIAlertAction(title: "好", style: .cancel, handler: nil)]
					self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				}
			}
		}
	}
	
	// Must be called on the session queue
	@discardableResult
	private func setRecordingQuality(_ quality: RecordingQuality) -> Bool {
		guard let frontCamera = frontCameraDeviceInput?.device,
			let backCamera = backCameraDeviceInput?.device else {
			return false
		}
		
		session.beginConfiguration()
		let isFrontCameraConfigured = setCaptureFormat(frontCamera, to: quality)
		let isBackCameraConfigured = setCaptureFormat(backCamera, to: quality)
		session.commitConfiguration()
		
		let isWithinBudget = session.hardwareCost <= 1.0 && session.systemPressureCost <= 1.0
		if isFrontCameraConfigured && isBackCameraConfigured && isWithinBudget {
			UserDefaults.standard.set(quality.rawValue, forKey: ViewController.recordingQualityDefaultsKey)
			return true
		}
		
		// Fall back to 720p for both cameras
		session.beginConfiguration()
		setCaptureFormat(frontCamera, to: .hd720p)
		setCaptureFormat(backCamera, to: .hd720p)
		session.commitConfiguration()
		
		UserDefaults.standard.set(RecordingQuality.hd720p.rawValue, forKey: ViewController.recordingQualityDefaultsKey)
		return false
	}
	
	private func updateResolutionControlWithRecordingQuality() {
		resolutionControl.selectedSegmentIndex = storedRecordingQuality.rawValue
	}
	
	/// Must be called on the session queue
	@discardableResult
	private func setCaptureFormat(_ camera: AVCaptureDevice, to quality: RecordingQuality) -> Bool {
		/*
		Pick the multi-cam supported format matching the quality that supports 30 fps and tops out at the lowest
		frame rate, to keep the session's cost down. Lock the camera at 30 fps.
		*/
		let matchingFormats = camera.formats.filter { format in
			format.isMultiCamSupported &&
				CMVideoFormatDescriptionGetDimensions(format.formatDescription).width == quality.width &&
				format.frameRateRange.contains(30)
		}
		guard let format = matchingFormats.min(by: { $0.frameRateRange.upperBound < $1.frameRateRange.upperBound }) else {
			print("Could not find a multi-cam \(quality.width)p format for \(camera.localizedName)")
			return false
		}
		
		do {
			try camera.lockForConfiguration()
			camera.activeFormat = format
			camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
			camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
			camera.unlockForConfiguration()
			
			return true
		} catch {
			print("Could not lock \(camera.localizedName) for configuration: \(error)")
			return false
		}
	}
	
	// MARK: Recording Movies
	
	// MARK: - Recording state, duration and controls
	
	private enum RecordingState {
		case idle, recording, paused
	}
	
	private var recordingState: RecordingState = .idle
	
	/// Recorded time excluding every paused interval.
	private var accumulatedDuration: TimeInterval = 0
	private var segmentStartDate: Date?
	private var pauseStartDate: Date?
	private var totalPausedDuration: TimeInterval = 0
	private var durationTimer: Timer?
	private var recordButtonCenterXConstraint: NSLayoutConstraint?
	
	private var currentDuration: TimeInterval {
		accumulatedDuration + (recordingState == .recording ? Date().timeIntervalSince(segmentStartDate ?? Date()) : 0)
	}
	
	private lazy var durationLabel: UILabel = {
		let label = UILabel()
		label.text = "00:00"
		label.textColor = .white
		label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
		label.textAlignment = .center
		label.translatesAutoresizingMaskIntoConstraints = false
		return label
	}()
	
	/// An iOS-style capsule with a red recording dot and a monospaced mm:ss timer.
	private lazy var durationView: UIView = {
		let container = UIView()
		container.translatesAutoresizingMaskIntoConstraints = false
		container.backgroundColor = UIColor(white: 0.08, alpha: 0.62)
		container.layer.cornerRadius = 17
		container.layer.cornerCurve = .continuous
		container.isHidden = true
		container.isUserInteractionEnabled = false
		
		let dot = UIView()
		dot.translatesAutoresizingMaskIntoConstraints = false
		dot.backgroundColor = .systemRed
		dot.layer.cornerRadius = 5
		container.addSubview(dot)
		container.addSubview(durationLabel)
		
		NSLayoutConstraint.activate([
			dot.widthAnchor.constraint(equalToConstant: 10),
			dot.heightAnchor.constraint(equalToConstant: 10),
			dot.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
			dot.centerYAnchor.constraint(equalTo: container.centerYAnchor),
			durationLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
			durationLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
			durationLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor)
		])
		return container
	}()
	
	/// Voice Memos-style round control: pause while recording, play to resume.
	private lazy var pauseButton: UIButton = {
		let button = UIButton(type: .custom)
		button.translatesAutoresizingMaskIntoConstraints = false
		button.backgroundColor = UIColor(white: 0.14, alpha: 0.58)
		button.layer.cornerRadius = 32
		button.layer.cornerCurve = .continuous
		button.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
		button.layer.borderWidth = 1
		button.tintColor = .white
		button.isHidden = true
		button.isAccessibilityElement = true
		button.addTarget(self, action: #selector(togglePause), for: .touchUpInside)
		return button
	}()
	
	// MARK: Duration
	
	private func beginDurationTracking() {
		accumulatedDuration = 0
		totalPausedDuration = 0
		pauseStartDate = nil
		segmentStartDate = Date()
		recordingState = .recording
		startDurationTimer()
		updateDurationLabel()
	}
	
	private func pauseDurationTracking() {
		if let start = segmentStartDate {
			accumulatedDuration += Date().timeIntervalSince(start)
		}
		segmentStartDate = nil
		pauseStartDate = Date()
		recordingState = .paused
		stopDurationTimer()
		updateDurationLabel()
	}
	
	/// Returns the accumulated pause time as a CMTime so both recorders can shift
	/// their sample timestamps by exactly the same amount.
	private func resumeDurationTracking() -> CMTime {
		if let pauseStart = pauseStartDate {
			totalPausedDuration += Date().timeIntervalSince(pauseStart)
		}
		pauseStartDate = nil
		segmentStartDate = Date()
		recordingState = .recording
		startDurationTimer()
		updateDurationLabel()
		return CMTime(seconds: totalPausedDuration, preferredTimescale: 1_000_000_000)
	}
	
	private func endDurationTracking() {
		stopDurationTimer()
		accumulatedDuration = 0
		totalPausedDuration = 0
		segmentStartDate = nil
		pauseStartDate = nil
		recordingState = .idle
		updateDurationLabel()
	}
	
	private func startDurationTimer() {
		stopDurationTimer()
		let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
			self?.updateDurationLabel()
		}
		RunLoop.main.add(timer, forMode: .common)
		durationTimer = timer
	}
	
	private func stopDurationTimer() {
		durationTimer?.invalidate()
		durationTimer = nil
	}
	
	private func updateDurationLabel() {
		let total = max(0, Int(currentDuration))
		durationLabel.text = String(format: "%02d:%02d", total / 60, total % 60)
	}
	
	// MARK: Pause / resume
	
	@objc private func togglePause() {
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		
		switch recordingState {
		case .recording:
			pauseDurationTracking()
			updateRecordingControls()
			dataOutputQueue.async {
				self.frontCameraMovieRecorder?.isPaused = true
				self.backCameraMovieRecorder?.isPaused = true
			}
			
		case .paused:
			let offset = resumeDurationTracking()
			updateRecordingControls()
			dataOutputQueue.async {
				self.frontCameraMovieRecorder?.timeOffset = offset
				self.backCameraMovieRecorder?.timeOffset = offset
				self.frontCameraMovieRecorder?.isPaused = false
				self.backCameraMovieRecorder?.isPaused = false
			}
			
		case .idle:
			break
		}
	}
	
	/// Single entry point for the recording UI: HUD visibility, pause icon,
	/// shutter state and the centered pause + stop pair.
	private func updateRecordingControls() {
		let isActive = recordingState != .idle
		
		recordButton.isRecording = isActive
		resolutionControl.isEnabled = session.isRunning && !isActive
		resolutionControl.isHidden = isActive
		durationView.isHidden = !isActive
		pauseButton.isHidden = !isActive
		
		let symbolName = recordingState == .paused ? "play.fill" : "pause.fill"
		let configuration = UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
		pauseButton.setImage(UIImage(systemName: symbolName, withConfiguration: configuration), for: .normal)
		pauseButton.accessibilityLabel = recordingState == .paused ? "继续录制" : "暂停录制"
		
		let offset: CGFloat = isActive ? 46 : 0
		if recordButtonCenterXConstraint?.constant != offset {
			recordButtonCenterXConstraint?.constant = offset
			UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85,
						   initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
				self.view.layoutIfNeeded()
			}
		}
	}
	
	private var frontCameraMovieRecorder: MovieRecorder?
	
	private var backCameraMovieRecorder: MovieRecorder?
	
	private var backgroundRecordingID: UIBackgroundTaskIdentifier?
	
	@IBOutlet private var recordButton: ShutterButton!
	
	// Dimensions of the latest frame delivered by each camera. Only accessed on the data output queue.
	private var frontCameraVideoDimensions = CMVideoDimensions()
	
	private var backCameraVideoDimensions = CMVideoDimensions()
	
	private let recordingFileDateFormatter: DateFormatter = {
		let dateFormatter = DateFormatter()
		dateFormatter.locale = Locale(identifier: "en_US_POSIX")
		dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
		return dateFormatter
	}()
	
	private var isRecording: Bool {
		backCameraMovieRecorder?.isRecording ?? false
	}
	
	private func updateRecordButtonWithRecordingState(_ isRecording: Bool) {
		// The shutter is a shape, not a label: a red circle means ready, a red
		// rounded square means recording. The button owns the animated transition.
		recordButton.isEnabled = session.isRunning
		updateRecordingControls()
	}

	@IBAction private func toggleMovieRecording(_ recordButton: UIButton) {
		UIImpactFeedbackGenerator(style: .medium).impactOccurred()
		recordButton.isEnabled = false
		
		let wasActive = recordingState != .idle
		
		// Duration state changes run on the main queue because the timer lives there.
		if wasActive {
			endDurationTracking()
		} else {
			beginDurationTracking()
		}
		updateRecordingControls()
		
		dataOutputQueue.async {
			defer {
				DispatchQueue.main.async {
					self.updateRecordButtonWithRecordingState(self.isRecording)
				}
			}
			
			if wasActive {
				self.stopRecordingAndSaveToPhotoLibrary(showSaveConfirmation: true)
			} else {
				self.startRecording()
			}
		}
	}
	
	// Must be called on the data output queue
	private func startRecording() {
		if UIDevice.current.isMultitaskingSupported {
			backgroundRecordingID = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
		}
		
		let audioSettings = createAudioSettings()
		let videoTransform = createVideoTransform()
		let bitRate = storedRecordingQuality.bitRate
		let recordingDate = recordingFileDateFormatter.string(from: Date())
		
		guard frontCameraVideoDimensions.width > 0,
			backCameraVideoDimensions.width > 0,
			let frontCameraMovieRecorder = makeMovieRecorder(camera: "front",
															 videoDimensions: frontCameraVideoDimensions,
															 bitRate: bitRate,
															 audioSettings: audioSettings,
															 videoTransform: videoTransform,
															 recordingDate: recordingDate),
			let backCameraMovieRecorder = makeMovieRecorder(camera: "back",
															videoDimensions: backCameraVideoDimensions,
															bitRate: bitRate,
															audioSettings: audioSettings,
															videoTransform: videoTransform,
															recordingDate: recordingDate) else {
			print("Could not start recording")
			endRecordingBackgroundTask()
			
			DispatchQueue.main.async {
				let message = "无法开始录制，请重试"
				let actions = [UIAlertAction(title: "好", style: .cancel, handler: nil)]
				self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
			}
			return
		}
		
		self.frontCameraMovieRecorder = frontCameraMovieRecorder
		self.backCameraMovieRecorder = backCameraMovieRecorder
		
		frontCameraMovieRecorder.startRecording()
		backCameraMovieRecorder.startRecording()
	}
	
	private func makeMovieRecorder(camera: String, videoDimensions: CMVideoDimensions, bitRate: Int, audioSettings: [String: Any], videoTransform: CGAffineTransform, recordingDate: String) -> MovieRecorder? {
		MovieRecorder(outputURL: createRecordingFileURL(recordingDate: recordingDate, camera: camera),
					  audioSettings: audioSettings,
					  videoSettings: createVideoSettings(dimensions: videoDimensions, bitRate: bitRate),
					  videoTransform: videoTransform)
	}
	
	// Finishes the recording so the movies saved so far don't end up with a gap
	private func stopRecordingIfNecessary() {
		dataOutputQueue.async {
			if self.isRecording {
				self.stopRecordingAndSaveToPhotoLibrary()
			}
		}
		
		// Interruptions and backgrounding must also tear down the timer and HUD.
		DispatchQueue.main.async {
			self.endDurationTracking()
			self.updateRecordButtonWithRecordingState(false)
		}
	}
	
	// Must be called on the data output queue.
	// showSaveConfirmation is true only when the user explicitly taps Stop: automatic
	// stops (backgrounding, interruptions) shouldn't surface a HUD nobody can see.
	private func stopRecordingAndSaveToPhotoLibrary(showSaveConfirmation: Bool = false) {
		let group = DispatchGroup()
		var recordedMovieURLs: [URL] = []
		
		for movieRecorder in [frontCameraMovieRecorder, backCameraMovieRecorder].compactMap({ $0 }) {
			group.enter()
			movieRecorder.stopRecording { movieURL in
				DispatchQueue.main.async {
					if let movieURL = movieURL {
						recordedMovieURLs.append(movieURL)
					}
					group.leave()
				}
			}
		}
		
		frontCameraMovieRecorder = nil
		backCameraMovieRecorder = nil
		
		group.notify(queue: DispatchQueue.main) {
			if recordedMovieURLs.isEmpty {
				let message = "录像未能保存"
				let actions = [UIAlertAction(title: "好", style: .cancel, handler: nil)]
				self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				
				self.endRecordingBackgroundTask()
			} else {
				self.saveMoviesToPhotoLibrary(recordedMovieURLs, showSaveConfirmation: showSaveConfirmation)
			}
		}
	}
	
	private func saveMoviesToPhotoLibrary(_ movieURLs: [URL], showSaveConfirmation: Bool) {
		PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
			guard status == .authorized else {
				// Keep the movies in the app's Documents folder, which is visible in the Files app
				self.moveMoviesToDocuments(movieURLs)
				self.endRecordingBackgroundTask()
				
				DispatchQueue.main.async {
					let message = "未获得相册权限，录像已保存到「文件」App → 我的 iPhone → \(Bundle.main.applicationName)"
					let actions = [
						UIAlertAction(title: "好", style: .cancel, handler: nil),
						UIAlertAction(title: "设置", style: .`default`, handler: { _ in
							if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
								UIApplication.shared.open(settingsURL, options: [:], completionHandler: nil)
							}
						})]
					self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
				}
				return
			}
			
			PHPhotoLibrary.shared().performChanges({
				for movieURL in movieURLs {
					// Setting shouldMoveFile to true makes the photo library take the file instead of copying it
					let options = PHAssetResourceCreationOptions()
					options.shouldMoveFile = true
					let creationRequest = PHAssetCreationRequest.forAsset()
					creationRequest.addResource(with: .video, fileURL: movieURL, options: options)
				}
			}, completionHandler: { success, error in
				if success {
					// Clean up any movie the photo library didn't move
					self.removeMoviesIfNeeded(movieURLs)
					
					// The HUD appears only after both movies are actually in the library,
					// never at the instant Stop is tapped.
					if showSaveConfirmation {
						DispatchQueue.main.async {
							self.showSaveToast("视频已保存到相册")
						}
					}
				} else {
					print("\(Bundle.main.applicationName) couldn't save the movies to the photo library: \(String(describing: error))")
					self.moveMoviesToDocuments(movieURLs)
					
					DispatchQueue.main.async {
						let message = "录像保存到相册失败，已转存到「文件」App → 我的 iPhone → \(Bundle.main.applicationName)"
						let actions = [UIAlertAction(title: "好", style: .cancel, handler: nil)]
						self.alert(title: Bundle.main.applicationName, message: message, actions: actions)
					}
				}
				
				self.endRecordingBackgroundTask()
			})
		}
	}
	
	private func moveMoviesToDocuments(_ movieURLs: [URL]) {
		guard let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
			return
		}
		
		for movieURL in movieURLs {
			do {
				try FileManager.default.moveItem(at: movieURL, to: documentsDirectory.appendingPathComponent(movieURL.lastPathComponent))
			} catch {
				print("Could not move \(movieURL.lastPathComponent) to the Documents folder: \(error)")
			}
		}
	}
	
	private func removeMoviesIfNeeded(_ movieURLs: [URL]) {
		for movieURL in movieURLs where FileManager.default.fileExists(atPath: movieURL.path) {
			try? FileManager.default.removeItem(at: movieURL)
		}
	}
	
	private func endRecordingBackgroundTask() {
		if let currentBackgroundRecordingID = backgroundRecordingID {
			backgroundRecordingID = UIBackgroundTaskIdentifier.invalid
			
			if currentBackgroundRecordingID != UIBackgroundTaskIdentifier.invalid {
				UIApplication.shared.endBackgroundTask(currentBackgroundRecordingID)
			}
		}
	}
	
	private func createAudioSettings() -> [String: Any] {
		let defaultAudioSettings: [String: Any] = [
			AVFormatIDKey: kAudioFormatMPEG4AAC,
			AVNumberOfChannelsKey: 1,
			AVSampleRateKey: 44_100,
			AVEncoderBitRateKey: 64_000]
		
		return microphoneAudioDataOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mp4) ?? defaultAudioSettings
	}

	private func createVideoSettings(dimensions: CMVideoDimensions, bitRate: Int) -> [String: Any] {
		/*
		Omitting the profile level lets the HEVC encoder pick one automatically, which is also portable across
		SDK versions: the AVVideoProfileLevelH265MainAutoLevel constant is no longer exposed to Swift.
		*/
		let compressionProperties: [String: Any] = [
			AVVideoAverageBitRateKey: bitRate,
			AVVideoExpectedSourceFrameRateKey: 30]
		
		return [AVVideoCodecKey: AVVideoCodecType.hevc,
				AVVideoWidthKey: Int(dimensions.width),
				AVVideoHeightKey: Int(dimensions.height),
				AVVideoCompressionPropertiesKey: compressionProperties]
	}
	
	private func createVideoTransform() -> CGAffineTransform {
		let deviceOrientation = UIDevice.current.orientation
		let videoOrientation = AVCaptureVideoOrientation(deviceOrientation: deviceOrientation) ?? .portrait
		
		/*
		Compute the transform from the cameras' video orientation to the device's orientation. The front camera
		delivers mirrored frames, so the same transform applies to the movies of both cameras.
		*/
		return backCameraVideoDataOutput.connection(with: .video)?.videoOrientationTransform(relativeTo: videoOrientation) ?? .identity
	}
	
	private func createRecordingFileURL(recordingDate: String, camera: String) -> URL {
		// Movies of the same recording share the date in their file name, so they are easy to pair up
		URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DualCam_\(recordingDate)_\(camera).mp4")
	}
	
	func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
		if output === backCameraVideoDataOutput {
			backCameraVideoDimensions = videoDimensions(of: sampleBuffer)
			backCameraMovieRecorder?.recordVideo(sampleBuffer: sampleBuffer)
		} else if output === frontCameraVideoDataOutput {
			frontCameraVideoDimensions = videoDimensions(of: sampleBuffer)
			frontCameraMovieRecorder?.recordVideo(sampleBuffer: sampleBuffer)
		} else if output === microphoneAudioDataOutput {
			// Both movies get the same audio
			frontCameraMovieRecorder?.recordAudio(sampleBuffer: sampleBuffer)
			backCameraMovieRecorder?.recordAudio(sampleBuffer: sampleBuffer)
		}
	}
	
	private func videoDimensions(of sampleBuffer: CMSampleBuffer) -> CMVideoDimensions {
		guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
			return CMVideoDimensions()
		}
		
		return CMVideoFormatDescriptionGetDimensions(formatDescription)
	}
	
	// MARK: - Session Cost Check
	
	struct ExceededCaptureSessionCosts: OptionSet {
		let rawValue: Int
		
		static let systemPressureCost = ExceededCaptureSessionCosts(rawValue: 1 << 0)
		static let hardwareCost = ExceededCaptureSessionCosts(rawValue: 1 << 1)
	}

	func checkSystemCost() {
		var exceededSessionCosts: ExceededCaptureSessionCosts = []
		
		if session.systemPressureCost > 1.0 {
			exceededSessionCosts.insert(.systemPressureCost)
		}
		
		if session.hardwareCost > 1.0 {
			exceededSessionCosts.insert(.hardwareCost)
		}
		
		switch exceededSessionCosts {
			
		case .systemPressureCost:
			// Choice #1: Reduce front camera resolution
			if reduceResolutionForCamera(.front) {
				checkSystemCost()
			}
				
			// Choice 2: Reduce the number of video input ports
			else if reduceVideoInputPorts() {
				checkSystemCost()
			}
				
			// Choice #3: Reduce back camera resolution
			else if reduceResolutionForCamera(.back) {
				checkSystemCost()
			}
				
			// Choice #4: Reduce front camera frame rate
			else if reduceFrameRateForCamera(.front) {
				checkSystemCost()
			}
				
			// Choice #5: Reduce frame rate of back camera
			else if reduceFrameRateForCamera(.back) {
				checkSystemCost()
			} else {
				print("Unable to further reduce session cost.")
			}
			
		case .hardwareCost:
			// Choice #1: Reduce front camera resolution
			if reduceResolutionForCamera(.front) {
				checkSystemCost()
			}
				
			// Choice 2: Reduce back camera resolution
			else if reduceResolutionForCamera(.back) {
				checkSystemCost()
			}
				
			// Choice #3: Reduce front camera frame rate
			else if reduceFrameRateForCamera(.front) {
				checkSystemCost()
			}
				
			// Choice #4: Reduce back camera frame rate
			else if reduceFrameRateForCamera(.back) {
				checkSystemCost()
			} else {
				print("Unable to further reduce session cost.")
			}
			
		case [.systemPressureCost, .hardwareCost]:
			// Choice #1: Reduce front camera resolution
			if reduceResolutionForCamera(.front) {
				checkSystemCost()
			}
				
			// Choice #2: Reduce back camera resolution
			else if reduceResolutionForCamera(.back) {
				checkSystemCost()
			}
				
			// Choice #3: Reduce front camera frame rate
			else if reduceFrameRateForCamera(.front) {
				checkSystemCost()
			}
				
			// Choice #4: Reduce back camera frame rate
			else if reduceFrameRateForCamera(.back) {
				checkSystemCost()
			} else {
				print("Unable to further reduce session cost.")
			}
			
		default:
			break
		}
	}
	
	func reduceResolutionForCamera(_ position: AVCaptureDevice.Position) -> Bool {
		for connection in session.connections {
			for inputPort in connection.inputPorts {
				if inputPort.mediaType == .video && inputPort.sourceDevicePosition == position {
					guard let videoDeviceInput: AVCaptureDeviceInput = inputPort.input as? AVCaptureDeviceInput else {
						return false
					}
					
					var dims: CMVideoDimensions
					
					var width: Int32
					var height: Int32
					var activeWidth: Int32
					var activeHeight: Int32
					
					dims = CMVideoFormatDescriptionGetDimensions(videoDeviceInput.device.activeFormat.formatDescription)
					activeWidth = dims.width
					activeHeight = dims.height
					
					if ( activeHeight <= 480 ) && ( activeWidth <= 640 ) {
						return false
					}
					
					let formats = videoDeviceInput.device.formats
					if let formatIndex = formats.firstIndex(of: videoDeviceInput.device.activeFormat) {
						
						for index in (0..<formatIndex).reversed() {
							let format = videoDeviceInput.device.formats[index]
							if format.isMultiCamSupported {
								dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
								width = dims.width
								height = dims.height
								
								if width < activeWidth || height < activeHeight {
									do {
										try videoDeviceInput.device.lockForConfiguration()
										videoDeviceInput.device.activeFormat = format
										
										videoDeviceInput.device.unlockForConfiguration()
										
										print("reduced width = \(width), reduced height = \(height)")
										
										return true
									} catch {
										print("Could not lock device for configuration: \(error)")
										
										return false
									}
									
								} else {
									continue
								}
							}
						}
					}
				}
			}
		}
		
		return false
	}

	func reduceFrameRateForCamera(_ position: AVCaptureDevice.Position) -> Bool {
		for connection in session.connections {
			for inputPort in connection.inputPorts {
				
				if inputPort.mediaType == .video && inputPort.sourceDevicePosition == position {
					guard let videoDeviceInput: AVCaptureDeviceInput = inputPort.input as? AVCaptureDeviceInput else {
						return false
					}
					let activeMinFrameDuration = videoDeviceInput.device.activeVideoMinFrameDuration
					var activeMaxFrameRate: Double = Double(activeMinFrameDuration.timescale) / Double(activeMinFrameDuration.value)
					activeMaxFrameRate -= 10.0
					
					// Cap the device frame rate to this new max, never allowing it to go below 15 fps
					if activeMaxFrameRate >= 15.0 {
						do {
							try videoDeviceInput.device.lockForConfiguration()
							videoDeviceInput.videoMinFrameDurationOverride = CMTimeMake(value: 1, timescale: Int32(activeMaxFrameRate))
							
							videoDeviceInput.device.unlockForConfiguration()
							
							print("reduced fps = \(activeMaxFrameRate)")
							
							return true
						} catch {
							print("Could not lock device for configuration: \(error)")
							return false
						}
					} else {
						return false
					}
				}
			}
		}
		
		return false
	}

	func reduceVideoInputPorts () -> Bool {
		var newConnection: AVCaptureConnection
		var result = false
		
		for connection in session.connections {
			for inputPort in connection.inputPorts where inputPort.sourceDeviceType == .builtInDualCamera {
				print("Changing input from dual to single camera")
				
				guard let videoDeviceInput: AVCaptureDeviceInput = inputPort.input as? AVCaptureDeviceInput,
					let wideCameraPort: AVCaptureInput.Port = videoDeviceInput.ports(for: .video,
																					 sourceDeviceType: .builtInWideAngleCamera,
																					 sourceDevicePosition: videoDeviceInput.device.position).first else {
																						return false
				}
				
				if let previewLayer = connection.videoPreviewLayer {
					newConnection = AVCaptureConnection(inputPort: wideCameraPort, videoPreviewLayer: previewLayer)
				} else if let savedOutput = connection.output {
					newConnection = AVCaptureConnection(inputPorts: [wideCameraPort], output: savedOutput)
				} else {
					continue
				}
				session.beginConfiguration()
				
				session.removeConnection(connection)
				
				if session.canAddConnection(newConnection) {
					session.addConnection(newConnection)
					
					session.commitConfiguration()
					result = true
				} else {
					print("Could not add new connection to the session")
					session.commitConfiguration()
					return false
				}
			}
		}
		return result
	}
	
	private func setRecommendedFrameRateRangeForPressureState(_ systemPressureState: AVCaptureDevice.SystemPressureState) {
		// The frame rates used here are for demonstrative purposes only for this app.
		// Your frame rate throttling may be different depending on your app's camera configuration.
		let pressureLevel = systemPressureState.level
		if pressureLevel == .serious || pressureLevel == .critical {
			if !isRecording {
				do {
					try self.backCameraDeviceInput?.device.lockForConfiguration()
					
					print("WARNING: Reached elevated system pressure level: \(pressureLevel). Throttling frame rate.")
					
					self.backCameraDeviceInput?.device.activeVideoMinFrameDuration = CMTimeMake(value: 1, timescale: 20 )
					self.backCameraDeviceInput?.device.activeVideoMaxFrameDuration = CMTimeMake(value: 1, timescale: 15 )
					
					self.backCameraDeviceInput?.device.unlockForConfiguration()
				} catch {
					print("Could not lock device for configuration: \(error)")
				}
			}
		} else if pressureLevel == .shutdown {
			print("Session stopped running due to system pressure level.")
		}
	}
}

extension AVCaptureDevice.Format {
	/// The range of frame rates the format supports, spanning all of its individual frame rate ranges
	var frameRateRange: ClosedRange<Double> {
		let minFrameRates = videoSupportedFrameRateRanges.map { Double($0.minFrameRate) }
		let maxFrameRates = videoSupportedFrameRateRanges.map { Double($0.maxFrameRate) }
		
		return (minFrameRates.min() ?? 0)...(maxFrameRates.max() ?? 0)
	}
}

// MARK: - Shutter Button

/// An iOS Camera-style shutter: a white outer ring with a red inner shape.
/// A circle means "ready to record", a rounded square means "recording / stop".
/// Pure geometry, no text and no image assets, so it stays crisp at any size.
/// Must remain internal (not private) so Interface Builder can resolve the class at runtime.
final class ShutterButton: UIButton {
	
	var isRecording = false {
		didSet {
			guard isRecording != oldValue else { return }
			applyInnerShape(animated: true)
		}
	}
	
	private let outerRing = UIView()
	private let innerShape = UIView()
	private var lastLayoutBounds: CGRect = .zero
	
	private enum Metrics {
		static let ringLineWidth: CGFloat = 4
		static let recordInset: CGFloat = 11
		static let stopInset: CGFloat = 21
		static let stopCornerRadius: CGFloat = 7
	}
	
	override init(frame: CGRect) {
		super.init(frame: frame)
		configure()
	}
	
	required init?(coder: NSCoder) {
		super.init(coder: coder)
		configure()
	}
	
	private func configure() {
		backgroundColor = .clear
		clipsToBounds = false
		isAccessibilityElement = true
		accessibilityTraits = .button
		
		outerRing.isUserInteractionEnabled = false
		outerRing.backgroundColor = .clear
		outerRing.layer.borderColor = UIColor.white.cgColor
		outerRing.layer.borderWidth = Metrics.ringLineWidth
		addSubview(outerRing)
		
		innerShape.isUserInteractionEnabled = false
		innerShape.backgroundColor = .systemRed
		addSubview(innerShape)
		
		applyInnerShape(animated: false)
		applyEnabledAppearance()
	}
	
	/// Enlarge the hit target slightly so the shutter stays easy to tap.
	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		return bounds.insetBy(dx: -6, dy: -6).contains(point)
	}
	
	override func layoutSubviews() {
		super.layoutSubviews()
		// Re-layout only when bounds change, otherwise this interrupts the
		// spring animation that morphs circle into rounded square.
		guard lastLayoutBounds != bounds else { return }
		lastLayoutBounds = bounds
		
		let side = min(bounds.width, bounds.height)
		let ringSide = side - Metrics.ringLineWidth
		outerRing.frame = CGRect(x: (bounds.width - ringSide) / 2,
								 y: (bounds.height - ringSide) / 2,
								 width: ringSide,
								 height: ringSide)
		outerRing.layer.cornerRadius = ringSide / 2
		
		let frame = innerShapeFrame()
		innerShape.frame = frame
		innerShape.layer.cornerRadius = isRecording ? Metrics.stopCornerRadius : frame.width / 2
	}
	
	private func innerShapeFrame() -> CGRect {
		let side = min(bounds.width, bounds.height)
		let inset = isRecording ? Metrics.stopInset : Metrics.recordInset
		let innerSide = side - inset * 2
		return CGRect(x: (bounds.width - innerSide) / 2,
					  y: (bounds.height - innerSide) / 2,
					  width: innerSide,
					  height: innerSide)
	}
	
	private func applyInnerShape(animated: Bool) {
		let frame = innerShapeFrame()
		let radius = isRecording ? Metrics.stopCornerRadius : frame.width / 2
		
		if animated {
			let radiusAnimation = CABasicAnimation(keyPath: "cornerRadius")
			radiusAnimation.fromValue = innerShape.layer.cornerRadius
			radiusAnimation.toValue = radius
			radiusAnimation.duration = 0.24
			radiusAnimation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
			innerShape.layer.add(radiusAnimation, forKey: "cornerRadius")
			
			UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.7,
						   initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
				self.innerShape.frame = frame
			}
		} else {
			innerShape.frame = frame
		}
		
		innerShape.layer.cornerRadius = radius
		accessibilityLabel = isRecording ? "停止录制" : "开始录制"
		accessibilityValue = isRecording ? "正在录制" : nil
	}
	
	override var isEnabled: Bool {
		didSet { applyEnabledAppearance() }
	}
	
	private func applyEnabledAppearance() {
		alpha = isEnabled ? 1.0 : 0.42
	}
	
	override var isHighlighted: Bool {
		didSet {
			guard isHighlighted != oldValue else { return }
			UIView.animate(withDuration: 0.12, delay: 0,
						   options: [.beginFromCurrentState, .allowUserInteraction]) {
				self.transform = self.isHighlighted
					? CGAffineTransform(scaleX: 0.93, y: 0.93)
					: .identity
			}
		}
	}
}

// MARK: - Save Toast (iOS-style HUD)

/// A lightweight, non-blocking capsule HUD: dark material background, an SF Symbol
/// checkmark and a short message. Auto-dismisses; never intercepts touches.
private final class SaveToastView: UIView {
	static let viewTag = 20261129
	
	private let effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
	
	init(message: String) {
		super.init(frame: .zero)
		
		isUserInteractionEnabled = false
		backgroundColor = UIColor(white: 0.08, alpha: 0.55)
		layer.cornerRadius = 22
		layer.cornerCurve = .continuous
		layer.shadowColor = UIColor.black.cgColor
		layer.shadowOpacity = 0.28
		layer.shadowRadius = 18
		layer.shadowOffset = CGSize(width: 0, height: 8)
		
		effectView.translatesAutoresizingMaskIntoConstraints = false
		effectView.clipsToBounds = true
		effectView.layer.cornerRadius = 22
		effectView.layer.cornerCurve = .continuous
		addSubview(effectView)
		NSLayoutConstraint.activate([
			effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
			effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
			effectView.topAnchor.constraint(equalTo: topAnchor),
			effectView.bottomAnchor.constraint(equalTo: bottomAnchor)
		])
		
		let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
		let symbolView = UIImageView(image: UIImage(systemName: "checkmark.circle.fill",
													  withConfiguration: symbolConfiguration))
		symbolView.tintColor = .systemGreen
		symbolView.setContentHuggingPriority(.required, for: .horizontal)
		
		let label = UILabel()
		label.text = message
		label.textColor = .white
		label.font = .preferredFont(forTextStyle: .subheadline)
		label.adjustsFontForContentSizeCategory = true
		label.numberOfLines = 1
		
		let stack = UIStackView(arrangedSubviews: [symbolView, label])
		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 9
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11)
		])
	}
	
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}
}
