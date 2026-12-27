package cn.lab7.nativevoice

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.*
import android.os.*
import android.speech.*
import android.speech.tts.TextToSpeech
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class MainActivity : ComponentActivity() {
 private val client=OkHttpClient.Builder().readTimeout(120,TimeUnit.SECONDS).build()
 private var url by mutableStateOf("")
 private var info by mutableStateOf("请先检测连接")
 private var text by mutableStateOf("")
 private var summary by mutableStateOf("")
 private var busy by mutableStateOf(false)
 private var recording by mutableStateOf(false)
 private var local by mutableStateOf(false)
 private var lastEngine="server"
 private var tts:TextToSpeech?=null
 private var speech:SpeechRecognizer?=null
 @Volatile private var active=false
 private var socket:WebSocket?=null
 private var runId=0
 private fun request(path:String, data:JSONObject?=null):JSONObject {
  val b=Request.Builder().url(url+path)
  if(data!=null)b.post(data.toString().toRequestBody("application/json".toMediaType()))
  return client.newCall(b.build()).execute().use {
   val result=JSONObject(it.body!!.string())
   check(it.isSuccessful){result.optString("error",it.code.toString())}
   result
  }
 }
 private fun work(task:()->String){
  busy=true
  thread {
   val result=runCatching(task).getOrElse{"请求失败 · "+it.message}
   runOnUiThread{busy=false; info=result}
  }
 }
 private fun record(){
  if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
   requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO),7);info="授权后再点开始";return
  }
  val id=++runId
  text="";summary=""
  val ok=packageManager.queryIntentServices(Intent(RecognitionService.SERVICE_INTERFACE),0)
   .any{!it.serviceInfo.name.contains("Fake")}
  val fallback=local&&!ok
  local=local&&ok
  lastEngine=if(local)"app" else "server"
  if(fallback){info="系统听写不可用，已回退服务器。确认上传录音后再点开始";return}
  recording=true; busy=true
  fun finish(message:String,words:String="")=runOnUiThread{
   if(id==runId){runId++;active=false;recording=false;busy=false;info=message;if(words.isNotBlank())text=words}
  }
  Handler(mainLooper).postDelayed({if(id==runId){finish("录音超时，请重试");socket?.cancel();speech?.cancel()}},65000)
  if(local){
   speech?.destroy()
   speech=SpeechRecognizer.createSpeechRecognizer(this).apply {
    setRecognitionListener(object:RecognitionListener{
     override fun onReadyForSpeech(b:Bundle?){info="正在听写"}
     override fun onResults(b:Bundle?)=finish("系统听写结束",b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty())
     override fun onError(e:Int){local=false;finish("系统识别失败 $e，已回退，下次将使用服务器")}
     override fun onPartialResults(b:Bundle?){if(id==runId) text=b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()}
     override fun onBeginningOfSpeech(){}
     override fun onEndOfSpeech(){}
     override fun onRmsChanged(v:Float){}
     override fun onBufferReceived(v:ByteArray?){}
     override fun onEvent(n:Int,b:Bundle?){}
    })
    startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).putExtra(RecognizerIntent.EXTRA_LANGUAGE,"zh-CN").putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS,true))
   }
   return
  }
  info="正在连接"
  active=true
  socket=client.newWebSocket(Request.Builder().url(url+"/ws/asr").build(),object:WebSocketListener(){
   override fun onOpen(ws:WebSocket,r:Response){ws.send("""{"type":"start","sample_rate":16000}""")}
   override fun onFailure(ws:WebSocket,t:Throwable,r:Response?){finish("连接失败 "+t.message)}
   override fun onMessage(ws:WebSocket,s:String){
    val msg=JSONObject(s)
    when(msg.optString("type")){
     "ready"->thread {
      try {
       val min=AudioRecord.getMinBufferSize(16000,16,2)
       val mic=AudioRecord(MediaRecorder.AudioSource.MIC,16000,16,2,maxOf(min,6400))
       try{
        mic.startRecording()
        runOnUiThread{if(id==runId)info="正在上传至实验服务器"}
        val frame=ByteArray(640)
        while(active&&id==runId){val n=mic.read(frame,0,640);check(n>0&&ws.send(frame.toByteString(0,n)))}
        ws.send("""{"type":"stop"}""")
       }finally{mic.release()}
      }catch(e:Exception){ws.cancel();finish("录音异常 "+e.message)}
     }
     "partial","segment"->runOnUiThread{if(id==runId)text=msg.optString("text")}
     "final"->{finish("转写结束",msg.optString("text"));ws.close(1000,null)}
    }
   }
  })
 }
 private fun bench():String{
  val batch="kotlin_"+System.currentTimeMillis()
  val items=request("/api/bench/corpus").getJSONArray("items")
  val lines=mutableListOf<String>()
  for(i in -1..2){
   val item=items.getJSONObject(maxOf(i,0))
   val key=item.getString("item_id")
   val wav=client.newCall(Request.Builder().url(url+"/api/bench/corpus/$key/audio").build()).execute().use{check(it.isSuccessful);it.body!!.bytes()}
   val req=Request.Builder().url(url+"/api/asr?format=wav").post(wav.toRequestBody("audio/wav".toMediaType())).build()
   val start=System.nanoTime()
   val out=client.newCall(req).execute().use{check(it.isSuccessful);JSONObject(it.body!!.string())}
   val total=(System.nanoTime()-start)/1e6
   if(i<0)continue
   val row=JSONObject().put("item_id",key).put("text",out.getString("text")).put("ref_text",item.getString("ref_text"))
    .put("audio_ms",out.getDouble("audio_ms")).put("total_ms",total).put("bytes",out.getInt("bytes"))
    .put("platform","android").put("device",Build.MODEL).put("engine","server").put("kind","asr")
    .put("batch_id",batch).put("test_mode","server_wav_batch").put("client_key","$batch|$key").put("notes","Kotlin WAV")
   val saved=request("/api/bench/submit",row)
   lines.add("$key · CER "+saved.optString("cer")+" · RTF "+saved.optString("rtf"))
  }
  return lines.joinToString("\n")
 }
 override fun onCreate(b:Bundle?){
  super.onCreate(b)
  url=getPreferences(0).getString("url","http://127.0.0.1:8776")!!
  tts=TextToSpeech(this){if(it==TextToSpeech.SUCCESS)tts?.language=java.util.Locale.CHINA}
  setContent {MaterialTheme {
   var page by remember{mutableIntStateOf(0)}
   Column(Modifier.fillMaxSize().safeDrawingPadding().padding(18.dp).verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(14.dp)){
    Text("语音实验 · Kotlin",style=MaterialTheme.typography.headlineSmall)
    Row {listOf("会议","对比","设置").forEachIndexed{i,s->TextButton(onClick={page=i},enabled=!busy){Text(s)}}}
    Text(info)
    when(page){
     0->{
      Button(onClick={if(recording){recording=false;if(local)speech?.stopListening() else active=false}else record()},enabled=!busy||recording){Text(if(recording)"停止" else if(local)"系统听写" else "开始并上传至服务器")}
      Button(onClick={work{
       val wav=client.newCall(Request.Builder().url(url+"/api/bench/corpus/zh_02/audio").build()).execute().use{check(it.isSuccessful);it.body!!.bytes()}
       val req=Request.Builder().url(url+"/api/asr?format=wav").post(wav.toRequestBody("audio/wav".toMediaType())).build()
       val result=client.newCall(req).execute().use{check(it.isSuccessful);JSONObject(it.body!!.string()).getString("text")}
       runOnUiThread{text=result;lastEngine="server";summary=""}
       "zh_02 已由服务器识别"
      }},enabled=!busy){Text("识别会议样本 zh_02")}
      OutlinedTextField(text,{text=it},label={Text("会议转写")},minLines=4,enabled=!busy)
      Button(onClick={work{
       val out=request("/api/meeting/summarize",JSONObject().put("transcript",text).put("asr_engine",lastEngine))
       runOnUiThread{summary=out.optString("summary")+"\n"+out.optJSONArray("actions")}
       if(out.optBoolean("degraded"))"已降级" else "纪要已保存"
      }},enabled=!busy&&text.isNotBlank()){Text("生成纪要")}
      Text(summary)
      TextButton(onClick={tts?.speak(summary,TextToSpeech.QUEUE_FLUSH,null,"summary")},enabled=summary.isNotBlank()){Text("系统朗读")}
     }
     1->{Text("固定语料 · 预热后测前三条，计时包含上传及下载。");Button(onClick={work{bench()}},enabled=!busy){Text("运行并上报")}}
     2->{
      OutlinedTextField(url,{url=it.trim().trimEnd('/')},label={Text("服务器地址")},enabled=!busy)
      Button(onClick={getPreferences(0).edit().putString("url",url).apply();work{request("/api/health").toString()}},enabled=!busy){Text("保存并检测")}
      Row{Switch(local,{local=it},enabled=!busy);Text("系统语音识别")}
     }
    }
   }
  }}
 }
 override fun onDestroy(){runId++;active=false;socket?.cancel();speech?.destroy();tts?.shutdown();super.onDestroy()}
}
