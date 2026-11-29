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
	
	/// While paused, incoming sample buffers are dropped instead of being appended.
	/// The capture session keeps running so both previews stay live.
	var isPaused = false
	
	/// Total time removed from the timeline by pauses. Subtracting it from every
	/// sample keeps the finished movie continuous (no frozen frame, no silent gap).
	/// Both recorders receive the same value so the two files stay in sync.
	var timeOffset = CMTime.zero
	
	private var lastVideoPTS = CMTime.invalid
	
	private var lastAudioPTS = CMTime.invalid
	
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
		timeOffset = .zero
		isPaused = false
		lastVideoPTS = .invalid
		lastAudioPTS = .invalid
		
		isRecording = true
	}
	
	func stopRecording(completion: @escaping (URL?) -> Void) {
		isRecording = false
		isPaused = false
		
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
		guard isRecording, !isPaused,
			let assetWriter = assetWriter,
			let assetWriterVideoInput = assetWriterVideoInput else {
				return
		}
		
		let buffer = retimed(sampleBuffer)
		let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
		
		guard startSessionIfNeeded(assetWriter, with: buffer),
			!lastVideoPTS.isValid || pts > lastVideoPTS else {
				return
		}
		
		if assetWriterVideoInput.isReadyForMoreMediaData {
			assetWriterVideoInput.append(buffer)
			lastVideoPTS = pts
		}
	}
	
	// Must be called on the data output queue
	func recordAudio(sampleBuffer: CMSampleBuffer) {
		guard isRecording, !isPaused,
			let assetWriter = assetWriter,
			let assetWriterAudioInput = assetWriterAudioInput else {
				return
		}
		
		let buffer = retimed(sampleBuffer)
		let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
		
		guard startSessionIfNeeded(assetWriter, with: buffer),
			!lastAudioPTS.isValid || pts > lastAudioPTS else {
				return
		}
		
		if assetWriterAudioInput.isReadyForMoreMediaData {
			assetWriterAudioInput.append(buffer)
			lastAudioPTS = pts
		}
	}
	
	/// Returns a copy of the sample buffer with every timestamp shifted earlier by
	/// `timeOffset`, so paused intervals disappear from the output timeline.
	/// The copy shares the original data buffers, so this is cheap enough per frame.
	private func retimed(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer {
		guard timeOffset.isValid, timeOffset.seconds > 0 else {
			return sampleBuffer
		}
		
		let count = CMSampleBufferGetNumSamples(sampleBuffer)
		guard count > 0 else { return sampleBuffer }
		
		var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
		guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer,
													  entryCount: count,
													  arrayToFill: &timing,
													  entriesNeededOut: nil) == noErr else {
			return sampleBuffer
		}
		
		for index in 0..<count {
			timing[index].presentationTimeStamp = CMTimeSubtract(timing[index].presentationTimeStamp, timeOffset)
			if timing[index].decodeTimeStamp.isValid {
				timing[index].decodeTimeStamp = CMTimeSubtract(timing[index].decodeTimeStamp, timeOffset)
			}
		}
		
		var copy: CMSampleBuffer?
		let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
														   sampleBuffer: sampleBuffer,
														   sampleTimingEntryCount: count,
														   sampleTimingArray: &timing,
														   sampleBufferOut: &copy)
		return status == noErr ? copy ?? sampleBuffer : sampleBuffer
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
