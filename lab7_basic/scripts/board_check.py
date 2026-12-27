import glob,serial,time,re,sys
ports=glob.glob('/dev/cu.usbmodem*')+glob.glob('/dev/cu.usbserial*')
if len(ports)!=1:sys.exit('USB serial device count '+str(len(ports)))
p=serial.Serial(port=None,baudrate=115200,timeout=.5)
p.dtr=False
p.rts=False
p.port=ports[0]
p.open()
print('connected',p.port,flush=True)
until=time.monotonic()+12
seen=set()
while time.monotonic()<until:
 line=p.readline().decode('utf8','ignore')
 for token in re.findall(r'ws://[\d.:]+|172\.20\.10\.\d+|WIFI_CONNECTED|wifi disconnected|Connection refused|Failed to connect|playback_done|WEBSOCKET_EVENT_CONNECTED|websocket_client|ESP_ERR_\w+|lab5 client started',line,re.I):
  if token not in seen:print(token,flush=True);seen.add(token)
p.close()
