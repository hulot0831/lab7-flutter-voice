import { audio } from '@kit.AudioKit'
import { common, abilityAccessCtrl } from '@kit.AbilityKit'
import { speechRecognizer, textToSpeech } from '@kit.CoreSpeechKit'
import { http } from '@kit.NetworkKit'
import { deviceInfo } from '@kit.BasicServicesKit'
interface Item { item_id:string; ref_text:string }
interface Reply { items:Item[]; summary:string; text:string; audio_ms:number; bytes:number; cer:number; rtf:number; degraded:boolean }
@Entry
@Component
struct Index {
  @State base:string='http://10.0.2.2:8776'
  @State transcript:string=''
  @State msg:string='先在设置中检测服务'
  @State busy:boolean=false
  @State recording:boolean=false
  @State fallback:boolean=false
  @State summary:string=''
  private voice?:textToSpeech.TextToSpeechEngine
  private rec?:speechRecognizer.SpeechRecognitionEngine
  private mic?:audio.AudioCapturer
  private session:string=''
  private actual:string='manual'
  private chunks:Array<ArrayBuffer>=[]
  @State language:string='zh-CN'
  async selectLanguage(lang:string):Promise<void>{
    if(this.busy||this.recording)return
    this.busy=true
    this.language=lang
    try{
      let engine=await speechRecognizer.createEngine({language:lang,online:1})
      engine.shutdown()
      this.fallback=false
      this.msg=lang+' 系统听写可用'
    }catch(err){
      this.fallback=true
      this.msg=lang+' 系统听写不可用，已切换服务器。确认后才上传。服务器模型主要支持中文。错误 '+(err as Error).message
    }finally{this.busy=false}
  }
  async speak():Promise<void>{
    try{
      this.voice?.shutdown()
      this.voice=await textToSpeech.createEngine({language:'zh-CN',person:0,online:1})
      this.voice.setListener({onStart:()=>{},onStop:()=>{},onComplete:()=>{},onError:()=>{this.msg='系统朗读失败'}})
      this.voice.speak(this.summary,{requestId:String(Date.now())})
    }catch(err){this.msg='系统朗读不可用'}
  }
  aboutToDisappear():void{
    this.voice?.shutdown()
    this.rec?.shutdown()
    this.mic?.release()
  }
  async listen():Promise<void>{
    this.busy=true
    try{
      if(this.recording){
        this.recording=false
        if(this.actual==='app'){
          this.rec?.finish(this.session)
          return
        }
        await this.mic?.stop()
        await this.mic?.release()
        this.mic=undefined
        let len=0
        this.chunks.forEach((b:ArrayBuffer)=>{len+=b.byteLength})
        let pcm=new Uint8Array(len)
        let off=0
        this.chunks.forEach((b:ArrayBuffer)=>{pcm.set(new Uint8Array(b),off);off+=b.byteLength})
        this.chunks=[]
        this.transcript=(await this.json('/api/asr',pcm.buffer as ArrayBuffer)).text
        this.msg='服务器已转写'
        return
      }
      let ctx=this.getUIContext().getHostContext() as common.UIAbilityContext
      let perm=await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(ctx,['ohos.permission.MICROPHONE'])
      if(perm.authResults[0]!==0){this.msg='未授权录音';return}
      if(this.fallback){
        this.actual='server'
        this.chunks=[]
        this.mic=await audio.createAudioCapturer({streamInfo:{samplingRate:audio.AudioSamplingRate.SAMPLE_RATE_16000,channels:audio.AudioChannel.CHANNEL_1,sampleFormat:audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,encodingType:audio.AudioEncodingType.ENCODING_TYPE_RAW},capturerInfo:{source:audio.SourceType.SOURCE_TYPE_MIC,capturerFlags:0}})
        this.mic.on('readData',(buf:ArrayBuffer)=>{if(this.chunks.length<3000)this.chunks.push(buf.slice(0))})
        await this.mic.start()
        this.msg='录音中，停止后上传'
        this.recording=true
        return
      }
      this.actual='app'
      this.session=String(Date.now())
      this.rec?.shutdown()
      this.rec=await speechRecognizer.createEngine({language:this.language,online:1})
      this.rec.setListener({
        onStart:()=>{this.msg='正在系统听写'},
        onEvent:()=>{},
        onResult:(id:string,r:speechRecognizer.SpeechRecognitionResult)=>{if(id===this.session)this.transcript=r.result},
        onComplete:()=>{this.recording=false;this.msg='听写完成'},
        onError:()=>{this.recording=false;this.fallback=true;this.msg='系统听写失败，已切换服务器，确认后重新录音'}
      })
      this.recording=true
      this.rec.startListening({sessionId:this.session,audioInfo:{audioType:'pcm',sampleRate:16000,soundChannel:1,sampleBit:16}})
    }catch(err){
      this.recording=false
      this.mic?.release()
      this.mic=undefined
      this.msg=this.fallback?'服务器录音或识别失败':'系统听写不可用，已切换服务器，确认后重新录音'
      this.fallback=true
    }finally{this.busy=false}
  }
  async call(path:string,body:string|ArrayBuffer='',binary:boolean=false):Promise<string|ArrayBuffer> {
    let req=http.createHttp()
    try {
      let opts:http.HttpRequestOptions={
        method:body===''?http.RequestMethod.GET:http.RequestMethod.POST,
        header:{'Content-Type':typeof body==='string'?'application/json':'audio/wav'},
        expectDataType:binary?http.HttpDataType.ARRAY_BUFFER:http.HttpDataType.STRING,
        readTimeout:120000,usingCache:false
      }
      if(body!=='') opts.extraData=body
      let res=await req.request(this.base+path,opts)
      if(res.responseCode!==200) throw new Error('HTTP '+res.responseCode)
      return res.result as string|ArrayBuffer
    } finally {req.destroy()}
  }
  async json(path:string,body:string|ArrayBuffer=''):Promise<Reply>{
    return JSON.parse(await this.call(path,body) as string) as Reply
  }
  async run(mode:number):Promise<void>{
    if(this.busy||this.recording)return
    this.busy=true
    this.msg='处理中…'
    try {
      if(mode===0){
        this.msg=(await this.call('/api/health') as string).slice(0,400)
       } else if(mode===3){
        let wav=await this.call('/api/bench/corpus/zh_02/audio','',true)
        this.transcript=(await this.json('/api/asr?format=wav',wav)).text
        this.actual='server'
        this.msg='zh_02 已由服务器识别，可编辑后生成纪要'
      } else if(mode===1){
        let v=await this.json('/api/meeting/summarize',JSON.stringify({transcript:this.transcript,asr_engine:this.actual}))
        this.summary=v.summary
        this.msg=(v.degraded?'已降级 ':'已保存 ')+v.summary
      } else {
        let items=(await this.json('/api/bench/corpus')).items
        let batch='ark_'+Date.now()
        this.msg='服务器 WAV 批量识别'
        for(let i=-1;i<3;i++){
          let item=items[Math.max(i,0)]
          let wav=await this.call('/api/bench/corpus/'+item.item_id+'/audio','',true)
          let start=Date.now()
          let a=await this.json('/api/asr?format=wav',wav)
          let elapsed=Date.now()-start
          if(i<0)continue
          let b=await this.json('/api/bench/submit',JSON.stringify({platform:'harmonyos',device:deviceInfo.productModel,engine:'server',kind:'asr',test_mode:'server_wav_batch',batch_id:batch,client_key:batch+item.item_id,item_id:item.item_id,ref_text:item.ref_text,text:a.text,total_ms:elapsed,audio_ms:a.audio_ms,bytes:a.bytes,notes:'ArkTS WAV'}))
          this.msg+='\n'+item.item_id+' CER '+b.cer+' RTF '+b.rtf
        }
      }
    } catch(err){this.msg='请求失败 '+(err as Error).message}
    finally{this.busy=false}
  }
  build(){
    Column({space:16}){
      Text('语音实验').fontSize(26).fontWeight(FontWeight.Bold)
      Tabs(){
        TabContent(){
          Column({space:12}){
            Button(this.recording?'停止':(this.fallback?'录音并上传至服务器':'系统听写')).enabled(!this.busy).onClick(()=>{this.listen()})
            TextArea({placeholder:'输入会议转写',text:this.transcript}).height(85).onChange((v:string)=>{this.transcript=v})
            Button('识别会议样本 zh_02').enabled(!this.busy&&!this.recording).onClick(()=>{this.run(3)})
            Button('朗读纪要').enabled(!this.recording&&this.summary.length>0).onClick(()=>{this.speak()})
            Button('生成纪要').enabled(!this.busy&&!this.recording&&this.transcript.length>0).onClick(()=>{this.run(1)})
          }
        }.tabBar('会议')
        TabContent(){Button('预热并测量三句 WAV').enabled(!this.busy).onClick(()=>{this.run(2)})}.tabBar('对比')
        TabContent(){
          Column({space:12}){
            TextInput({text:this.base}).onChange((v:string)=>{this.base=v})
            Button('切换系统听写语言 · '+this.language).enabled(!this.busy&&!this.recording).onClick(()=>{this.selectLanguage(this.language==='zh-CN'?'en-US':'zh-CN')})
            Button('检测服务器').onClick(()=>{this.run(0)})
          }
        }.tabBar('设置')
      }.height(420)
      Scroll(){Text(this.msg).width('100%')}.layoutWeight(1)
    }.padding(24).height('100%')
  }
}
