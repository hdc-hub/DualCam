/*
See the LICENSE.txt file for this sample’s licensing information.

Abstract:
Records movies using AVAssetWriter.
*/

import Foundation
import AVFoundation

class MovieRecorder {
	
	private var assetWriter: AVAssetWriter?
	
	private var assetWriterVideoInput: AVAssetWriterInput?
	
	private var assetWriterAudioInput: AVAssetWriterInput?
	
	private var outputFileURL: URL
	
	// Presentation time of the first appended sample buffer. Sample buffers that start earlier are dropped.
	private var sessionStartTime = CMTime.invalid
	
	private var didReportFailure = false
	
	private(set) var isRecording = false
	
	init?(outputURL: URL, audioSettings: [String: Any], videoSettings: [String: Any], videoTransform: CGAffineTransform) {
		self.outputFileURL = outputURL
		
		// AVAssetWriter fails if a file already exists at the output URL
		try? FileManager.default.removeItem(at: outputURL)
		
		guard let assetWriter = try? AVAssetWriter(url: outputURL, fileType: .mp4) else {
			print("Could not create an asset writer for \(outputURL.lastPathComponent)")
			return nil
		}
		
		// Add an audio input
		let assetWriterAudioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
		assetWriterAudioInput.expectsMediaDataInRealTime = true
		assetWriter.add(assetWriterAudioInput)
		
		// Add a video input
		let assetWriterVideoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
		assetWriterVideoInput.expectsMediaDataInRealTime = true
		assetWriterVideoInput.transform = videoTransform
		assetWriter.add(assetWriterVideoInput)
		
		self.assetWriter = assetWriter
		self.assetWriterAudioInput = assetWriterAudioInput
		self.assetWriterVideoInput = assetWriterVideoInput
	}
	
	func startRecording() {
		sessionStartTime = .invalid
		didReportFailure = false
		
		isRecording = true
	}
	
	func stopRecording(completion: @escaping (URL?) -> Void) {
		isRecording = false
		
		guard let assetWriter = assetWriter else {
			completion(nil)
			return
		}
		
		self.assetWriter = nil
		
		guard assetWriter.status != .unknown else {
			// Nothing was appended to the asset writer, so there is no movie to save
			try? FileManager.default.removeItem(at: outputFileURL)
			completion(nil)
			return
		}
		
		assetWriter.finishWriting {
			if assetWriter.status == .completed {
				completion(assetWriter.outputURL)
			} else {
				print("Could not finish recording \(assetWriter.outputURL.lastPathComponent): \(String(describing: assetWriter.error))")
				
				try? FileManager.default.removeItem(at: assetWriter.outputURL)
				
				completion(nil)
			}
		}
	}
	
	// Must be called on the data output queue
	func recordVideo(sampleBuffer: CMSampleBuffer) {
		guard isRecording,
			let assetWriter = assetWriter,
			let assetWriterVideoInput = assetWriterVideoInput,
			startSessionIfNeeded(assetWriter, with: sampleBuffer) else {
				return
		}
		
		if assetWriterVideoInput.isReadyForMoreMediaData {
			assetWriterVideoInput.append(sampleBuffer)
		}
	}
	
	// Must be called on the data output queue
	func recordAudio(sampleBuffer: CMSampleBuffer) {
		guard isRecording,
			let assetWriter = assetWriter,
			let assetWriterAudioInput = assetWriterAudioInput,
			startSessionIfNeeded(assetWriter, with: sampleBuffer) else {
				return
		}
		
		if assetWriterAudioInput.isReadyForMoreMediaData {
			assetWriterAudioInput.append(sampleBuffer)
		}
	}
	
	/*
	Starts the asset writer's session at the presentation time of the first sample buffer, whichever track it
	belongs to. Returns whether the sample buffer is part of the recording: sample buffers that start before the
	session do not belong to it. Microphone buffers arrive with a latency, so the first ones may.
	*/
	private func startSessionIfNeeded(_ assetWriter: AVAssetWriter, with sampleBuffer: CMSampleBuffer) -> Bool {
		switch assetWriter.status {
		case .unknown:
			assetWriter.startWriting()
			
			sessionStartTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
			assetWriter.startSession(atSourceTime: sessionStartTime)
			
		case .writing:
			break
			
		default:
			if !didReportFailure {
				didReportFailure = true
				print("Recording failed: \(String(describing: assetWriter.error))")
			}
			
			return false
		}
		
		return assetWriter.status == .writing && CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= sessionStartTime
	}
}
