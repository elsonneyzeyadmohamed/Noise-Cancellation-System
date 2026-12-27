"""ANC Audio Dashboard. Launch with: python main.py"""
import tkinter as tk
from tkinter import ttk, filedialog, messagebox
import threading, queue, time, math, wave, struct, os
import numpy as np
from analysis import analyze
from playback import Player
import theme
from widgets import Card, Btn, StatusPill, KpiCard, SeekBar
from sources import DemoSource, SerialSource
from store import SampleStore
from matplotlib.figure import Figure
from matplotlib.backends.backend_tkagg import FigureCanvasTkAgg, NavigationToolbar2Tk

RATE = 16000

class Dashboard:
    def __init__(self, root):
        self.root=root; root.title('ANC Audio Dashboard'); root.geometry('1200x850'); root.minsize(900,680)
        self.q=queue.Queue(); self.store=SampleStore(RATE*60);self.sample_rate=RATE;self.running=False; self.connected=False;self.source=None; self.mode=tk.StringVar(value='Demo Mode'); self.duration=tk.StringVar(value='5'); self.status=tk.StringVar(value='Demo ready'); self.orig=self.store.orig;self.enh=self.store.enh; self.playing=False; self.after_id=None
        theme.init(root); root.configure(bg=theme.BG); self.style=ttk.Style(); self.style.configure('TFrame',background=theme.BG); self.style.configure('TLabel',background=theme.BG,foreground=theme.TEXT); self.style.configure('TCombobox',fieldbackground=theme.INPUT,background=theme.CARD2,foreground=theme.TEXT); self.style.configure('TEntry',fieldbackground=theme.INPUT,foreground=theme.TEXT)
        self.build(); self.player=Player(self.play_data,lambda:self.sample_rate); self.refresh_ports(); self.root.after(80,self.drain)
    def build(self):
        outer=tk.Frame(self.root,bg=theme.BG,padx=18,pady=14); outer.pack(fill='both',expand=True)
        head=tk.Frame(outer,bg=theme.HEADER,padx=16,pady=12);head.pack(fill='x',pady=(0,10));tk.Label(head,text='ANC  /  AUDIO WORKSPACE',font=theme.F.h1,fg=theme.TEXT,bg=theme.HEADER).pack(side='left');tk.Label(head,text='LIVE SIGNAL ANALYSIS',font=theme.F.small_b,fg=theme.MUTED,bg=theme.HEADER).pack(side='right')
        conn=Card(outer,'Connection & capture',pad=10);conn.pack(fill='x',pady=(0,8)); row=conn.body
        self.port=ttk.Combobox(row,width=12,state='readonly');self.port.pack(side='left',padx=(0,5));Btn(row,'Refresh',self.refresh_ports,icon='refresh',height=32).pack(side='left',padx=3)
        ttk.Combobox(row,textvariable=self.mode,values=['Demo Mode','FPGA Hardware'],state='readonly',width=15).pack(side='left',padx=6)
        Btn(row,'Connect',self.connect,'success',icon='plug',height=32).pack(side='left',padx=3);Btn(row,'Disconnect',self.disconnect,'secondary',height=32).pack(side='left',padx=3)
        self.capture_mode=tk.StringVar(value='Live Streaming');ttk.Combobox(row,textvariable=self.capture_mode,values=['Live Streaming','Fixed-Duration Capture'],state='readonly',width=22).pack(side='left',padx=(14,5))
        ttk.Label(row,text='seconds').pack(side='left');ttk.Entry(row,textvariable=self.duration,width=5).pack(side='left',padx=5)
        Btn(row,'Start',self.start,'primary',icon='play').pack(side='left',padx=3);Btn(row,'Stop',self.stop,'secondary',icon='stop').pack(side='left',padx=3);Btn(row,'Capture',self.capture,'danger',icon='rec').pack(side='left',padx=3)
        self.pill=StatusPill(row);self.pill.pack(side='right',padx=3);tk.Label(conn.body,textvariable=self.status,bg=theme.CARD,fg=theme.MUTED,font=theme.F.small).pack(anchor='w',pady=(8,0))
        actions=Card(outer,'Recording & playback position',pad=8);actions.pack(fill='x',pady=(0,8));pr=actions.body
        self.seek=tk.DoubleVar(value=0);self.seekbar=SeekBar(pr,self.seek_change);self.seekbar.pack(side='left',fill='x',expand=True,padx=8);self.play_info=tk.Label(pr,text='00:00 / 00:00',bg=theme.CARD,fg=theme.MUTED,font=theme.F.mono_s);self.play_info.pack(side='left',padx=8);Btn(pr,'Load WAV Pair',self.load_pair,'secondary',icon='refresh').pack(side='right',padx=3);Btn(pr,'Save WAV pair',self.save,'primary',icon='save').pack(side='right',padx=3)
        cards=tk.Frame(outer,bg=theme.BG);cards.pack(fill='x',pady=(0,8));self.k_rms_o=KpiCard(cards,'Original RMS',theme.ORIG);self.k_rms_o.pack(side='left',fill='x',expand=True,padx=(0,5));self.k_rms_e=KpiCard(cards,'Enhanced RMS',theme.ENH);self.k_rms_e.pack(side='left',fill='x',expand=True,padx=5);self.k_red=KpiCard(cards,'Noise reduction',theme.PRIMARY);self.k_red.pack(side='left',fill='x',expand=True,padx=5);self.k_rate=KpiCard(cards,'Sample rate',theme.DIFF);self.k_rate.pack(side='left',fill='x',expand=True,padx=(5,0))
        panels=tk.Frame(outer,bg=theme.BG);panels.pack(fill='both',expand=True)
        self.axes=[];self.canvases=[]
        for i,(title,clr,which) in enumerate([('ORIGINAL  /  d_q',theme.ORIG,'original'),('ENHANCED  /  e1_out',theme.ENH,'enhanced'),('SPECTRUM  /  FFT',theme.DIFF,None)]):
            c=Card(panels,title,pad=5);c.grid(row=0,column=i,sticky='nsew',padx=4);panels.columnconfigure(i,weight=1,uniform='visual');
            if which:
                bar=tk.Frame(c.body,bg=theme.CARD);bar.pack(fill='x',pady=(0,5));Btn(bar,'Play',lambda w=which:self.play(w),'success' if which=='enhanced' else 'primary',icon='play',height=30).pack(side='left',padx=2);Btn(bar,'Stop',self.stop_playback,'secondary',icon='stop',height=30).pack(side='left',padx=2)
            fig=Figure(figsize=(3.7,4.2),dpi=100);fig.patch.set_facecolor(theme.CARD);fig.subplots_adjust(left=.18,right=.98,top=.92,bottom=.13);ax=fig.add_subplot(111);self.axes.append(ax);cv=FigureCanvasTkAgg(fig,master=c.body);cv.get_tk_widget().pack(fill='both',expand=True);self.canvases.append(cv)
        panels.rowconfigure(0,weight=1)
        self.ax1,self.ax2,self.ax3=self.axes
    def refresh_ports(self):
        try:
            from serial.tools import list_ports
            ports=[p.device for p in list_ports.comports()]
        except Exception: ports=[]
        self.port['values']=ports
        if ports:self.port.current(0)
    def connect(self):
        if self.mode.get()=='Demo Mode':
            self.connected=True;self.source=DemoSource(self.accept_samples);self.source.open();self.status.set('CONNECTED • SIMULATED DATA (Demo Mode)');self.pill.set('DEMO CONNECTED',theme.OK,'pulse');return
        if not self.port.get(): messagebox.showerror('No COM port','Select a detected serial port first.'); return
        self.status.set('Hardware UART is control/telemetry only; this RTL build has no audio sample streaming endpoint. Use Demo Mode or add the audio stream bridge.'); messagebox.showwarning('Audio stream unavailable','The current RTL UART bridge carries AXI register commands, not d_q/e1_out sample packets.');
    def disconnect(self):
        self.stop();self.connected=False
        if self.source:self.source.close();self.source=None
        self.status.set('Disconnected');self.pill.set('OFFLINE',theme.FAINT)
    def start(self):
        if self.mode.get()!='Demo Mode': self.connect(); return
        if self.running:return
        if not self.connected:self.connect()
        if not isinstance(self.source,DemoSource):return
        self.running=True;self.source.enabled=True; self.status.set('LIVE • SIMULATED DATA');self.pill.set('LIVE DEMO',theme.OK,'pulse')
    def accept_samples(self,a,b):self.q.put((a,b))
    def drain(self):
        changed=False
        while not self.q.empty():
            a,b=self.q.get();self.store.append(a,b);changed=True
        self.orig=self.store.orig;self.enh=self.store.enh
        if changed:self.draw()
        self.root.after(80,self.drain)
    def draw(self):
        t=np.arange(len(self.orig))/self.sample_rate; self.ax1.clear();self.ax2.clear();self.ax3.clear()
        self.ax1.plot(t,self.orig,color=theme.ORIG,lw=.7);self.ax2.plot(t,self.enh,color=theme.ENH,lw=.7)
        for ax,title in [(self.ax1,'Original microphone • d_q'),(self.ax2,'Enhanced ANC output • e1_out')]:ax.set_title(title,loc='left',fontsize=10);ax.set_ylabel('Amplitude');ax.grid(True,alpha=.2)
        self.ax2.set_xlabel('Time (s)')
        metrics=analyze(self.orig,self.enh,self.sample_rate)
        if metrics:
            f,a,b=metrics['f'],metrics['spec_o'],metrics['spec_e'];self.ax3.plot(f,a,label='Original',color=theme.ORIG,lw=.9);self.ax3.plot(f,b,label='Enhanced',color=theme.ENH,lw=.9);self.ax3.set_xlim(0,4000);self.ax3.legend(loc='upper right',fontsize=8,facecolor=theme.CARD,edgecolor=theme.BORDER,labelcolor=theme.TEXT)
        for ax in (self.ax1,self.ax2,self.ax3):
            ax.set_facecolor(theme.CARD);ax.tick_params(colors=theme.MUTED,labelsize=8);ax.xaxis.label.set_color(theme.MUTED);ax.yaxis.label.set_color(theme.MUTED);ax.title.set_color(theme.TEXT);ax.grid(True,color=theme.BORDER,alpha=.55);[sp.set_color(theme.BORDER) for sp in ax.spines.values()]
        self.ax3.set_title('Frequency spectrum comparison',loc='left',fontsize=10);self.ax3.set_xlabel('Frequency (Hz)');self.ax3.set_ylabel('Magnitude (dBFS)');self.ax3.grid(True,alpha=.2)
        if metrics:
            self.k_rms_o.set(f"{metrics['rms_o']:.3f}",f"{metrics['rms_o_db']:.1f} dBFS");self.k_rms_e.set(f"{metrics['rms_e']:.3f}",f"{metrics['rms_e_db']:.1f} dBFS");self.k_red.set(f"{metrics['reduction_db']:.1f} dB",f"{metrics['reduction_pct']:.1f}% RMS reduction");self.k_rate.set(f"{self.sample_rate/1000:g} kHz",f"{len(self.orig)/self.sample_rate:.1f}s loaded")
        for canvas in self.canvases:canvas.draw_idle()
    def stop(self):
        self.running=False
        if isinstance(self.source,DemoSource):self.source.enabled=False
        self.status.set('Stopped • recording retained');self.pill.set('CONNECTED / IDLE',theme.WARN)
    def capture(self):
        if self.mode.get()!='Demo Mode':self.connect();return
        try: seconds=max(.1,min(60,float(self.duration.get())))
        except ValueError:messagebox.showerror('Invalid duration','Enter a capture duration from 0.1 to 60 seconds.');return
        self.store.clear();self.sample_rate=RATE;self.orig=self.store.orig;self.enh=self.store.enh;self.start();self.status.set(f'CAPTURING {seconds:g}s • SIMULATED DATA');self.root.after(int(seconds*1000),self.finish_capture)
    def finish_capture(self):self.stop();self.status.set('Capture complete • SIMULATED DATA')
    def save(self):
        if not len(self.orig):messagebox.showinfo('No recording','Start live mode or capture audio before saving.');return
        folder=filedialog.askdirectory(title='Choose WAV output directory')
        if not folder:return
        for name,data in [('original',self.orig),('enhanced',self.enh)]:
            pcm=np.clip(data,-1,1); pcm=(pcm*32767).astype('<i2')
            with wave.open(os.path.join(folder,f'anc_{name}.wav'),'wb') as w:w.setnchannels(1);w.setsampwidth(2);w.setframerate(self.sample_rate);w.writeframes(pcm.tobytes())
        messagebox.showinfo('Saved',f'Saved original and enhanced WAV files to\n{folder}')
    def play(self,which):
        try:
            self.player.play(which);self.playing=True;self.root.after(80,self.update_player)
        except Exception as e:messagebox.showerror('Playback unavailable',str(e))
    def play_data(self,which):return self.orig if which=='original' else self.enh
    def load_pair(self):
        original=filedialog.askopenfilename(title='Select original / before WAV',filetypes=[('WAV audio','*.wav')])
        if not original:return
        enhanced=filedialog.askopenfilename(title='Select enhanced / after WAV',filetypes=[('WAV audio','*.wav')])
        if not enhanced:return
        try:
            a,ra=self.read_wav(original);b,rb=self.read_wav(enhanced)
            if ra!=rb:raise ValueError(f'Sample rates differ ({ra} Hz and {rb} Hz). Please choose a pair with matching sample rates.')
            if len(a)!=len(b):
                n=min(len(a),len(b));a,b=a[:n],b[:n]
            if not len(a):raise ValueError('The selected WAV files contain no audio samples.')
            self.stop();self.store.clear();self.sample_rate=ra;self.store.append(a,b);self.orig=self.store.orig;self.enh=self.store.enh;self.status.set(f'Loaded WAV pair • {ra:,} Hz • {len(a)/ra:.2f} s');self.pill.set('FILES LOADED',theme.PRIMARY);self.draw()
        except Exception as exc:messagebox.showerror('Could not load WAV pair',str(exc))
    @staticmethod
    def read_wav(path):
        with wave.open(path,'rb') as w:
            channels,width,rate,count=w.getnchannels(),w.getsampwidth(),w.getframerate(),w.getnframes();raw=w.readframes(count)
        if width==1:x=(np.frombuffer(raw,dtype=np.uint8).astype(np.float32)-128.0)/128.0
        elif width==2:x=np.frombuffer(raw,dtype='<i2').astype(np.float32)/32768.0
        elif width==3:
            v=np.frombuffer(raw,dtype=np.uint8).reshape(-1,3).astype(np.int32);i=v[:,0]|(v[:,1]<<8)|(v[:,2]<<16);i=(i^0x800000)-0x800000;x=i.astype(np.float32)/8388608.0
        elif width==4:x=np.frombuffer(raw,dtype='<i4').astype(np.float32)/2147483648.0
        else:raise ValueError(f'Unsupported PCM sample width: {width*8} bits.')
        if channels>1:x=x.reshape(-1,channels).mean(axis=1)
        return x.astype(np.float32),rate
    def update_player(self):
        if not self.playing:return
        self.player.poll();pos=self.player.position;dur=self.player.duration
        frac=pos/dur if dur else 0;self.seek.set(frac);self.seekbar.set(frac);self.play_info.config(text=f'{pos:0.1f} / {dur:0.1f} s')
        if self.player.state=='stopped':self.playing=False;return
        self.root.after(80,self.update_player)
    def stop_playback(self):
        self.player.stop()
        self.playing=False; self.play_info.config(text='Playback stopped')
    def seek_change(self,value,final=False):
        frac=float(value[0]) if isinstance(value,tuple) else float(value)
        if hasattr(self,'player') and self.player.duration:self.player.seek(frac)

if __name__=='__main__':
    root=tk.Tk(); app=Dashboard(root); root.mainloop()
