import MetalKit
import ParsecSDK
import os

private let nv12Source = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 uv; };
vertex VOut vs(uint vid [[vertex_id]], constant float4 &crop [[buffer(0)]]) {
	float2 p = float2(float(vid & 1), float(vid >> 1));
	VOut o;
	o.pos = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
	o.uv = crop.xy + p * crop.zw;
	return o;
}
fragment float4 fs(VOut in [[stage_in]], texture2d<float> yt [[texture(0)]], texture2d<float> ct [[texture(1)]], sampler s [[sampler(0)]]) {
	float y = (yt.sample(s, in.uv).r - 0.0625) * 1.164;
	float2 c = ct.sample(s, in.uv).rg - 0.5;
	return float4(y + 1.793 * c.y, y - 0.213 * c.x - 0.533 * c.y, y + 2.112 * c.x, 1.0);
}
"""

private let frameCallback: ParsecFrameCallback = { frame, image, opaque in
	guard let frame = frame, let image = image, let opaque = opaque else { return }
	Unmanaged<ParsecMetalRenderer>.fromOpaque(opaque).takeUnretainedValue().upload(frame.pointee, image)
}

extension ParsecFrame {
	var isWholeNV12: Bool {
		let w = Int(width), h = Int(height), stride = Int(fullWidth), rows = Int(fullHeight)
		return format == FORMAT_NV12 && w > 0 && h > 0 && stride >= 2 * ((w + 1) / 2) && rows >= h && Int(size) >= stride * rows + stride * ((h + 1) / 2)
	}
}

// Each renderer receives the session whose video and dimensions it owns.
struct ParsecMetalSource {
	let pollFrame: (UInt32, ParsecFrameCallback, UnsafeRawPointer) -> ParsecStatus
	let setDimensions: (CGFloat, CGFloat, CGFloat) -> Void
	let receivedFrame: (ParsecFrame, UnsafeRawPointer) -> Void
	let publishStats: (Double, String) -> Void
	let collectStats: () -> Bool
	let reportError: (NSError) -> Void
	var videoScaling: () -> VideoScaling = { .fit }

	static var primary: ParsecMetalSource {
		ParsecMetalSource(pollFrame: { CParsec.pollFrame(timeout: $0, callback: $1, opaque: $2) },
			setDimensions: { CParsec.setFrame($0, $1, $2) },
			receivedFrame: { frame, image in
				DispatchQueue.main.async {
					if let next = ParsecBackgroundManager.shared.onNextFrame {
						ParsecBackgroundManager.shared.onNextFrame = nil
						next()
					}
				}
				if #available(iOS 15.0, *) { PictureInPictureManager.shared.feedFrame(frame, image) }
			}, publishStats: { rate, line in
				DispatchQueue.main.async {
					CParsec.drawRate = rate
					CParsec.renderStats = line
				}
			}, collectStats: { SettingsHandler.showRenderStats },
			reportError: { error in appNote("[render] gpu error \(error.code)") },
			videoScaling: { SettingsHandler.primaryVideoScaling })
	}
}

class ParsecMetalRenderer: NSObject, MTKViewDelegate {
	private let source: ParsecMetalSource
	private let queue: MTLCommandQueue
	private let pipeline: MTLRenderPipelineState
	private let sampler: MTLSamplerState
	private let inFlight = DispatchSemaphore(value: 3)
	private var planes: [(y: MTLTexture, c: MTLTexture)?] = [nil, nil, nil]
	private var current = -1
	private var newFrame = false
	private var frameSize = CGSize.zero
	let updateImage: () -> Void
	static var unusable = false
	var onUndrawable: ((String) -> Void)?
	private var undrawable = 0

	var device: MTLDevice { queue.device }

	private var lastSize: CGSize = .zero
	private var lastScale: CGFloat = 0

	private let lock = NSLock()
	private var running = false
	private var redraw = true
	private var drawnScaling = VideoScaling.fit
	private var layer: CAMetalLayer?
	private var pollTimeout: UInt32 = 16
	private let stopped = DispatchSemaphore(value: 0)
	private var lastCommitted: MTLCommandBuffer?

	private var drawnFrames = 0
	private var lastRateSample = CACurrentMediaTime()
	private var arrivals = 0
	private var lastArrival: CFTimeInterval = 0
	private var lastShownArrival: CFTimeInterval = 0
	private var arrivalGaps: [CFTimeInterval] = []
	private var waited: CFTimeInterval = 0
	private var uploading: CFTimeInterval = 0
	private var polls = 0
	private var ticks = 0
	private var gpu: CFTimeInterval = 0
	private var gpuCount = 0
	private var shown: CFTimeInterval = 0
	private var shownCount = 0
	private var collectStats = false
	private var gpuErrorSeen = false

	init?(_ device: MTLDevice, _ updateImage: @escaping () -> Void, source: ParsecMetalSource = .primary) {
		guard let queue = device.makeCommandQueue() else { return nil }
		let pipeline: MTLRenderPipelineState
		do {
			let library = try device.makeLibrary(source: nv12Source, options: nil)
			let desc = MTLRenderPipelineDescriptor()
			desc.vertexFunction = library.makeFunction(name: "vs")
			desc.fragmentFunction = library.makeFunction(name: "fs")
			desc.colorAttachments[0].pixelFormat = .bgra8Unorm
			pipeline = try device.makeRenderPipelineState(descriptor: desc)
		} catch {
			source.reportError(error as NSError)
			return nil
		}
		let sd = MTLSamplerDescriptor()
		sd.minFilter = .linear
		sd.magFilter = .linear
		guard let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
		self.source = source
		self.collectStats = source.collectStats()
		self.queue = queue
		self.pipeline = pipeline
		self.sampler = sampler
		self.updateImage = updateImage
		super.init()
	}

	func reset() {
		planes = [nil, nil, nil]
		current = -1
		lastArrival = 0
		lastShownArrival = 0
		lock.lock()
		redraw = true
		lock.unlock()
	}

	func setRunning(_ run: Bool, layer: CAMetalLayer?, fps: Int) {
		lock.lock()
		guard run != running else {
			lock.unlock()
			return
		}
		running = run
		if run {
			redraw = true
			gpuErrorSeen = false
			self.layer = layer
			pollTimeout = UInt32(max(1000 / max(fps, 1), 8))
		}
		lock.unlock()
		if run {
			let t = Thread { [weak self] in self?.loop() }
			t.name = "OpenParsec render"
			t.qualityOfService = .userInteractive
			t.start()
		} else {
			stopped.wait()
			lastCommitted?.waitUntilScheduled()
			lastCommitted = nil
		}
	}

	private func loop() {
		while true {
			lock.lock()
			let go = running
			let timeout = pollTimeout
			lock.unlock()
			guard go else { break }
			inFlight.wait()
			let pollStart = CACurrentMediaTime()
			let uploadedBefore = uploading
			let status = source.pollFrame(timeout, frameCallback, Unmanaged.passUnretained(self).toOpaque())
			waited += CACurrentMediaTime() - pollStart - (uploading - uploadedBefore)
			polls += 1
			let scaling = source.videoScaling()
			lock.lock()
			let want = redraw || newFrame || scaling != drawnScaling
			redraw = false
			lock.unlock()
			if want {
				drawnScaling = scaling
				newFrame = false
				present(scaling: scaling)
			} else {
				inFlight.signal()
			}
			publishStats()
			if status == PARSEC_NOT_RUNNING {
				usleep(useconds_t(timeout) * 1000)
			}
		}
		stopped.signal()
	}

	fileprivate func upload(_ f: ParsecFrame, _ image: UnsafeRawPointer) {
		let w = Int(f.width), h = Int(f.height), stride = Int(f.fullWidth), rows = Int(f.fullHeight)
		guard f.isWholeNV12 else {
			cannotDraw("format \(f.format.rawValue)")
			return
		}
		let slot = (current + 1) % planes.count
		if planes[slot]?.y.width != w || planes[slot]?.y.height != h {
			planes[slot] = makePlanes(w, h)
		}
		guard let p = planes[slot] else {
			cannotDraw("no texture for \(w)x\(h)")
			return
		}
		undrawable = 0
		let started = CACurrentMediaTime()
		if lastArrival > 0 { arrivalGaps.append(started - lastArrival) }
		lastArrival = started
		p.y.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: image, bytesPerRow: stride)
		p.c.replace(region: MTLRegionMake2D(0, 0, (w + 1) / 2, (h + 1) / 2), mipmapLevel: 0, withBytes: image + stride * rows, bytesPerRow: stride)
		uploading += CACurrentMediaTime() - started
		arrivals += 1
		current = slot
		newFrame = true
		frameSize = CGSize(width: w, height: h)
		source.receivedFrame(f, image)
	}

	private func cannotDraw(_ why: String) {
		undrawable += 1
		guard undrawable >= 30, let report = onUndrawable else { return }
		onUndrawable = nil
		DispatchQueue.main.async { report(why) }
	}

	private func makePlanes(_ w: Int, _ h: Int) -> (y: MTLTexture, c: MTLTexture)? {
		let yd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
		let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: (w + 1) / 2, height: (h + 1) / 2, mipmapped: false)
		guard let y = queue.device.makeTexture(descriptor: yd), let c = queue.device.makeTexture(descriptor: cd) else { return nil }
		return (y, c)
	}

	private func present(scaling: VideoScaling) {
		lock.lock()
		let layer = self.layer
		lock.unlock()
		guard let drawable = layer?.nextDrawable() else {
			retryPresent()
			return
		}
		let pass = MTLRenderPassDescriptor()
		pass.colorAttachments[0].texture = drawable.texture
		pass.colorAttachments[0].loadAction = .clear
		pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
		pass.colorAttachments[0].storeAction = .store
		guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else {
			retryPresent()
			return
		}
		if current >= 0, let p = planes[current] {
			let d = CGSize(width: drawable.texture.width, height: drawable.texture.height)
			var w = d.width
			var h = d.height
			var crop = SIMD4<Float>(0, 0, 1, 1)
			switch scaling {
			case .fit:
				let s = min(d.width / frameSize.width, d.height / frameSize.height)
				w = frameSize.width * s
				h = frameSize.height * s
			case .fill:
				let s = max(d.width / frameSize.width, d.height / frameSize.height)
				let fx = Float(d.width / (frameSize.width * s))
				let fy = Float(d.height / (frameSize.height * s))
				crop = SIMD4<Float>((1 - fx) / 2, (1 - fy) / 2, fx, fy)
			case .stretch:
				break
			}
			enc.setViewport(MTLViewport(originX: Double((d.width - w) / 2), originY: Double((d.height - h) / 2), width: Double(w), height: Double(h), znear: 0, zfar: 1))
			enc.setVertexBytes(&crop, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
			enc.setRenderPipelineState(pipeline)
			enc.setFragmentTexture(p.y, index: 0)
			enc.setFragmentTexture(p.c, index: 1)
			enc.setFragmentSamplerState(sampler, index: 0)
			enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
		}
		enc.endEncoding()
		#if !targetEnvironment(simulator)
		let arrivedAt = collectStats && lastArrival > lastShownArrival ? lastArrival : 0
		lastShownArrival = lastArrival
		if arrivedAt > 0 {
			drawable.addPresentedHandler { [weak self] d in
				let at = d.presentedTime
				guard at > 0, let self = self else { return }
				self.lock.lock()
				self.shown += at - arrivedAt
				self.shownCount += 1
				self.lock.unlock()
			}
		}
		#endif
		cb.present(drawable)
		let sem = inFlight
		let collect = collectStats
		cb.addCompletedHandler { [weak self] cb in
			sem.signal()
			guard let self = self else { return }
			self.lock.lock()
			if collect && cb.error == nil {
				self.gpu += cb.gpuEndTime - cb.gpuStartTime
				self.gpuCount += 1
			}
			let firstError = cb.error != nil && !self.gpuErrorSeen
			if firstError { self.gpuErrorSeen = true }
			self.lock.unlock()
			if firstError, let error = cb.error as NSError? {
				self.source.reportError(error)
			}
		}
		cb.commit()
		lastCommitted = cb
		drawnFrames += 1
	}

	private func retryPresent() {
		lock.lock()
		redraw = true
		lock.unlock()
		inFlight.signal()
	}

	private func publishStats() {
		let now = CACurrentMediaTime()
		let elapsed = now - lastRateSample
		guard elapsed >= 1 else { return }
		if elapsed <= 2 {
			lock.lock()
			let line = collectStats ? statsLine(elapsed) : ""
			lock.unlock()
			let rate = Double(drawnFrames) / elapsed
			source.publishStats(rate, line)
		}
		lock.lock()
		ticks = 0
		gpu = 0
		gpuCount = 0
		shown = 0
		shownCount = 0
		lock.unlock()
		drawnFrames = 0
		lastRateSample = now
		collectStats = source.collectStats()
		arrivals = 0
		arrivalGaps.removeAll()
		waited = 0
		uploading = 0
		polls = 0
	}

	private func statsLine(_ elapsed: CFTimeInterval) -> String {
		let ms = { (t: CFTimeInterval, n: Int) in n > 0 ? String(format: "%.1f", t * 1000 / Double(n)) : "-" }
		let mean = arrivalGaps.isEmpty ? 0 : arrivalGaps.reduce(0, +) / Double(arrivalGaps.count)
		let jitter = arrivalGaps.isEmpty ? 0 : (arrivalGaps.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(arrivalGaps.count)).squareRoot()
		return "New \(Int((Double(arrivals) / elapsed).rounded()))fps    Wait \(ms(waited, polls))ms    Upload \(ms(uploading, arrivals))ms    GPU \(ms(gpu, gpuCount))ms    Shown \(ms(shown, shownCount))ms    Jitter \(String(format: "%.1f", jitter * 1000))ms    Refresh \(Int((Double(ticks) / elapsed).rounded()))Hz"
	}

	func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { }

	func draw(in view: MTKView) {
		var changed = false
		let sizeInPoints = view.bounds.size
		guard sizeInPoints.width.isFinite, sizeInPoints.height.isFinite,
			sizeInPoints.width > 0, sizeInPoints.height > 0,
			view.contentScaleFactor.isFinite, view.contentScaleFactor > 0 else { return }
		if sizeInPoints != lastSize || abs(view.contentScaleFactor - lastScale) > 0.01 {
			source.setDimensions(sizeInPoints.width, sizeInPoints.height, view.contentScaleFactor)
			lastSize = sizeInPoints
			lastScale = view.contentScaleFactor
			changed = true
		}
		let size = CGSize(width: max(1, (sizeInPoints.width * view.contentScaleFactor).rounded()), height: max(1, (sizeInPoints.height * view.contentScaleFactor).rounded()))
		if view.drawableSize != size {
			view.drawableSize = size
			changed = true
		}
		let fps = view.preferredFramesPerSecond > 0 ? view.preferredFramesPerSecond : 60
		lock.lock()
		ticks += 1
		pollTimeout = UInt32(max(1000 / fps, 8))
		if changed { redraw = true }
		lock.unlock()
		updateImage()
	}
}
