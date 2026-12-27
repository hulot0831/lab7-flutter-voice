import SwiftUI
import Speech
import AVFoundation

typealias Dict = [String:Any]
struct Issue: LocalizedError {
    let errorDescription:String?
    init(_ message:String){ errorDescription=message }
}
@MainActor final class Lab:ObservableObject {
    @Published var status="请在设置中检测连接"
    @Published var text=""
    @Published var summary=""
    @Published var busy=false
    @Published var recording=false
    @Published var system=true
    @Published var base=UserDefaults.standard.string(forKey:"base") ?? "http://127.0.0.1:8776"
    var actual="server"
    let player=AVSpeechSynthesizer()
    let recognizer=SFSpeechRecognizer(locale:Locale(identifier:"zh-CN"))
    let mic=AVAudioEngine()
    var task:SFSpeechRecognitionTask?
    var input:SFSpeechAudioBufferRecognitionRequest?
    var url:URL?
    var generation=0
    func request(_ path:String,_ body:Dict?=nil,wav:Data?=nil) async throws -> Data {
        guard let u=URL(string:base+path),["http","https"].contains(u.scheme) else{throw Issue("地址错误")}
        var r=URLRequest(url:u,timeoutInterval:120)
        if body != nil || wav != nil {
            r.httpMethod="POST"
            r.setValue(wav == nil ? "application/json":"audio/wav",forHTTPHeaderField:"Content-Type")
            if let body {r.httpBody=try JSONSerialization.data(withJSONObject:body)} else {r.httpBody=wav}
        }
        let (data,response)=try await URLSession.shared.data(for:r)
        guard (response as? HTTPURLResponse)?.statusCode==200 else{throw Issue("服务请求失败 "+String(decoding:data.prefix(200),as:UTF8.self))}
        return data
    }
    func json(_ path:String,_ body:Dict?=nil,wav:Data?=nil) async throws -> Dict {
        guard let o=try JSONSerialization.jsonObject(with:await request(path,body,wav:wav)) as? Dict else {throw Issue("响应无效")}
        return o
    }
    func run(_ operation:@escaping ()async throws->String){
        guard !busy else{return}
        busy=true;status="处理中…"
        Task{defer{busy=false}; do{status=try await operation()}catch{status=error.localizedDescription}}
    }
    func begin() async throws -> String {
        let audio=AVAudioSession.sharedInstance()
        let allowed:Bool=await withCheckedContinuation{c in audio.requestRecordPermission{c.resume(returning:$0)}}
        guard allowed else{throw Issue("麦克风权限未开启")}
        if system {
            let auth:SFSpeechRecognizerAuthorizationStatus=await withCheckedContinuation{c in SFSpeechRecognizer.requestAuthorization{c.resume(returning:$0)}}
            guard auth == .authorized,recognizer?.isAvailable==true else{
                system=false
                return "系统听写不可用，已回退。确认上传后再次点击开始。"
            }
        }
        generation+=1
        let id=generation
        task?.cancel();text="";summary="";actual=system ? "app":"server"
        try audio.setCategory(.playAndRecord,mode:.measurement,options:[.defaultToSpeaker])
        try audio.setActive(true)
        let node=mic.inputNode
        let format=node.outputFormat(forBus:0)
        guard format.sampleRate>0 else {throw Issue("输入设备不可用")}
        if system,let recognizer {
            let req=SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults=true;input=req
            task=recognizer.recognitionTask(with:req){[weak self] result,err in
                Task{@MainActor in
                    guard let self,self.generation==id else{return}
                    if let result{self.text=result.bestTranscription.formattedString}
                    if err != nil || result?.isFinal==true{
                        if self.recording{self.halt()}
                        if let err{self.status="听写失败，已回退 "+err.localizedDescription; self.system=false}
                    }
                }
            }
            node.installTap(onBus:0,bufferSize:1024,format:format){b,_ in req.append(b)}
        }else{
            let u=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".caf")
            url=u
            let file=try AVAudioFile(forWriting:u,settings:format.settings)
            node.installTap(onBus:0,bufferSize:1024,format:format){b,_ in try? file.write(from:b)}
        }
        do{try mic.start();recording=true}catch{node.removeTap(onBus:0);throw error}
        return system ? "系统听写中":"录音中，停止后上传"
    }
    func halt(){
        mic.stop();mic.inputNode.removeTap(onBus:0);input?.endAudio();input=nil;recording=false
    }
    func stop() async throws -> String{
        halt()
        guard actual=="server",let u=url else{return "系统听写已停止"}
        defer{try? FileManager.default.removeItem(at:u)}
        let f=try AVAudioFile(forReading:u)
        let fmt=AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        guard let conv=AVAudioConverter(from:f.processingFormat,to:fmt),let buf=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:16000) else{throw Issue("音频转换失败")}
        let dest=u.deletingPathExtension().appendingPathExtension("wav")
        defer{try? FileManager.default.removeItem(at:dest)}
        var out:AVAudioFile?=try AVAudioFile(forWriting:dest,settings:fmt.settings,commonFormat:.pcmFormatInt16,interleaved:false)
        var error:NSError?
        while true{
            let state=conv.convert(to:buf,error:&error){count,status in
                let b=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:count)!
                try? f.read(into:b)
                status.pointee=b.frameLength>0 ? .haveData:.endOfStream
                return b.frameLength>0 ? b:nil
            }
            if let error{throw error}
            if buf.frameLength>0{try out?.write(from:buf)}
            if state == .endOfStream || buf.frameLength==0{break}
        }
        out=nil
        text=try await json("/api/asr?format=wav",wav:Data(contentsOf:dest))["text"] as? String ?? ""
        return "服务器转写完成"
    }
    func verifySample() async throws -> String {
        let v=try await json("/api/health")
        guard v["mode"] as? String=="real" else{throw Issue("需要真实服务")}
        let wav=try await request("/api/bench/corpus/zh_02/audio")
        let a=try await json("/api/asr?format=wav",wav:wav)
        guard let x=a["text"] as? String,!x.isEmpty else{throw Issue("语音样本识别失败")}
        text=x; actual="server"
        let m=try await json("/api/meeting/summarize",["transcript":x,"asr_engine":actual])
        summary=m["summary"] as? String ?? ""
        let note=m["degraded"] as? Bool==true ? "降级":"已保存"
        return "real · zh_02 会议"+note+"\n"+(try await bench())
    }
    func bench() async throws -> String{
        let batch="swift_"+UUID().uuidString
        guard let items=try await json("/api/bench/corpus")["items"] as? [Dict],items.count>=3 else{throw Issue("缺少语料")}
        var lines=[String]()
        for i in -1...2{
            let item=items[max(i,0)]
            guard let key=item["item_id"] as? String else{throw Issue("缺少编号")}
            let wav=try await request("/api/bench/corpus/"+key+"/audio")
            let t=ProcessInfo.processInfo.systemUptime
            let a=try await json("/api/asr?format=wav",wav:wav)
            let ms=(ProcessInfo.processInfo.systemUptime-t)*1000
            if i<0{continue}
            var data:Dict=["platform":"ios","device":UIDevice.current.model+" "+UIDevice.current.systemVersion,"kind":"asr","engine":"server","test_mode":"server_wav_batch","batch_id":batch,"client_key":batch+key,"item_id":key,"total_ms":ms,"notes":"Swift WAV"]
            data["ref_text"]=item["ref_text"]
            for field in ["audio_ms","text","bytes"]{data[field]=a[field]}
            let saved=try await json("/api/bench/submit",data)
            lines.append("\(key)  CER \(saved["cer"] ?? "—")  RTF \(saved["rtf"] ?? "—")")
        }
        return lines.joined(separator:"\n")
    }
}
@main struct VoiceNative:App{
    @StateObject private var lab=Lab()
    var body:some Scene{WindowGroup{
        VStack{
            Text(lab.status).font(.footnote).padding()
            TabView{
                Form{
                    Button(lab.recording ? "停止" : lab.system ? "系统听写":"录音并上传至实验服务器"){
                        lab.run{if lab.recording{return try await lab.stop()};return try await lab.begin()}
                    }
                    Button("固定样本联测（上传 WAV 并保存）"){lab.run{try await lab.verifySample()}}.disabled(lab.recording)
                    TextEditor(text:$lab.text).frame(minHeight:130)
                    Button("生成纪要"){
                        lab.run{
                            let v=try await lab.json("/api/meeting/summarize",["transcript":lab.text,"asr_engine":lab.actual])
                            lab.summary=v["summary"] as? String ?? ""
                            return v["degraded"] as? Bool == true ? "已降级":"纪要已保存"
                        }
                    }.disabled(lab.recording || lab.text.isEmpty)
                    Text(lab.summary)
                    Button("朗读"){lab.player.speak(AVSpeechUtterance(string:lab.summary))}.disabled(lab.recording || lab.summary.isEmpty)
                }.tabItem{Label("会议",systemImage:"mic")}
                Form{Button("预热并测量三条服务器 WAV"){lab.run{try await lab.bench()}}.disabled(lab.recording)}.tabItem{Label("对比",systemImage:"chart.bar")}
                Form{
                    TextField("实验服务器",text:$lab.base).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("保存并检测"){lab.run{
                        let v=try await lab.json("/api/health")
                        UserDefaults.standard.set(lab.base,forKey:"base")
                        return "已连接 "+(v["mode"] as? String ?? "")
                    }}
                    Toggle("优先使用系统听写",isOn:$lab.system)
                }.disabled(lab.recording).tabItem{Label("设置",systemImage:"gear")}
            }.disabled(lab.busy).onAppear{
                let args=ProcessInfo.processInfo.arguments
                if let i=args.firstIndex(of:"--lab7-check"),args.count>i+1,lab.status=="请在设置中检测连接"{
                    lab.base=args[i+1]
                    lab.run{try await Task.sleep(nanoseconds:1_000_000_000);return try await lab.verifySample()}
                }
            }
        }
    }}
}
