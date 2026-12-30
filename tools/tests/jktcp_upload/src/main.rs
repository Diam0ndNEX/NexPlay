// 12.5.2: cargo run --release -- 15940 1   (version of jktcp in Cargo.toml: 0.1.7 breaks, 0.1.8 passes)
// One bulk upload through jktcp to a fake peer which checks the packet stream. Peer reads in bursts (as a busy tunnel)
// and now and then sends a few bytes back (as HTTP/2 WINDOW_UPDATEs do during a file transfer).
use std::{net::{IpAddr,Ipv6Addr},time::{Duration,Instant}};
use jktcp::{adapter::Adapter, packets::{Ipv6Packet,TcpPacket,TcpFlags}};
use tokio::io::{AsyncReadExt,AsyncWriteExt};
const TOTAL: usize = 24*1024*1024;
#[tokio::main]
async fn main(){
  let mss: usize = std::env::args().nth(1).unwrap().parse().unwrap();
  let back: bool = std::env::args().nth(2).unwrap()=="1";
  let mut bad=0;
  for run in 0..8 { let r=tokio::time::timeout(Duration::from_secs(40),one(mss,back)).await.unwrap_or(Err("stalled 40 s".into()));
    println!("  run {run}: {}", match &r {Ok(s)=>s.clone(),Err(e)=>{bad+=1;format!("BROKEN: {e}")}}); }
  println!("mss {mss} back {back}: {bad} of 8 broken");
}
async fn one(mss:usize,back:bool)->Result<String,String>{
  let h=IpAddr::V6(Ipv6Addr::new(0xfd00,0,0,0,0,0,0,1)); let p6=Ipv6Addr::new(0xfd00,0,0,0,0,0,0,2); let p=IpAddr::V6(p6);
  let IpAddr::V6(h6)=h else {unreachable!()};
  let (a,b)=tokio::io::duplex(32*1024);
  let mut ad=Adapter::new(Box::new(a),h,p); ad.set_mss(mss); let mut ah=ad.to_async_handle();
  let (mut rx,mut tx)=tokio::io::split(b);
  let peer=tokio::spawn(async move{
    let (mut exp,mut myseq,mut got,mut n)=(0u32,1000u32,0usize,0u64);
    loop{
      let mut hd=[0u8;40]; rx.read_exact(&mut hd).await.map_err(|e|format!("transport closed: {e}"))?;
      if hd[0]>>4!=6 || hd[6]!=6 {return Err(format!("packet framing lost after {got} bytes"));}
      let len=u16::from_be_bytes([hd[4],hd[5]]) as usize; let mut pl=vec![0;len]; rx.read_exact(&mut pl).await.map_err(|e|e.to_string())?;
      let t=TcpPacket::parse(&pl).map_err(|e|format!("bad packet after {got}: {e}"))?;
      n+=1; if n%7==0 {tokio::time::sleep(Duration::from_micros(300)).await;}
      let mut out=|seq:u32,ack:u32,f:TcpFlags,d:&[u8]| Ipv6Packet::create(p6,h6,jktcp_proto(),64,&TcpPacket::create(p,h,t.destination_port,t.source_port,seq,ack,f,65535,&[],d));
      if t.flags.syn {exp=t.sequence_number.wrapping_add(1); let o=out(myseq,exp,TcpFlags{syn:true,ack:true,..Default::default()},&[]); myseq+=1; tx.write_all(&o).await.map_err(|e|e.to_string())?; continue;}
      if t.flags.rst {return Err(format!("reset by our side after {got}"));}
      if t.payload.is_empty(){continue;}
      if t.sequence_number==exp { if t.payload.iter().any(|&x|x!=0x5a){return Err(format!("wrong data after {got}"));} exp=exp.wrapping_add(t.payload.len() as u32); got+=t.payload.len(); }
      let d:&[u8]=if back&&n%3==0 {b"window!"} else {&[]};
      let o=out(myseq,exp,TcpFlags{ack:true,psh:!d.is_empty(),..Default::default()},d); myseq=myseq.wrapping_add(d.len() as u32);
      tx.write_all(&o).await.map_err(|e|e.to_string())?;
      if got>=TOTAL {return Ok(got);}
    }});
  let t0=Instant::now();
  let mut s=ah.connect(5000).await.map_err(|e|format!("connect {e}"))?;
  let buf=vec![0x5a;16384];
  let w=async{ for _ in 0..TOTAL/16384 { s.write_all(&buf).await.map_err(|e|format!("write: {:?}",e.kind()))?; } s.flush().await.map_err(|e|format!("flush: {:?}",e.kind()))?; Ok::<_,String>(()) };
  let wr=tokio::spawn(async{}); drop(wr);
  let (w,p)=tokio::join!(w,peer); let p=p.unwrap(); p.clone().map_err(|e|format!("{e} / {w:?}"))?; w?;
  Ok(format!("ok, {} ms",t0.elapsed().as_millis()))
}
fn jktcp_proto()->jktcp::packets::ProtocolNumber{jktcp::packets::ProtocolNumber::Tcp}
