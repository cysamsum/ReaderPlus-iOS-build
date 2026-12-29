#import <Foundation/Foundation.h>
#import "RPSpeech.h"
#import "SRWebSocket.h"
#include <errno.h>

// Exercise real delegate handlers and timers without making network requests.
@interface ReaderPlusSpeechConnection (TransportTests)
-(SRWebSocket*)socketWithRequest:(NSURLRequest*)request;
-(NSTimeInterval)retryDelay;
@end
@interface ReaderPlusTestSocket:SRWebSocket
@property(nonatomic)BOOL closed;
@end
@implementation ReaderPlusTestSocket
-(void)open{}
-(void)close{self.closed=YES;}
@end
@interface ReaderPlusTestConnection:ReaderPlusSpeechConnection
@property(nonatomic,strong)NSMutableArray *sockets;
@end
@implementation ReaderPlusTestConnection
-(SRWebSocket*)socketWithRequest:(NSURLRequest*)request{
 ReaderPlusTestSocket *socket=[[ReaderPlusTestSocket alloc]initWithURLRequest:request];
 if(!self.sockets)self.sockets=[NSMutableArray array];[self.sockets addObject:socket];return socket;
}
-(NSTimeInterval)retryDelay{return .01;}
@end
static void waitRetry(void){[[NSRunLoop currentRunLoop]runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.04]];}
static void failSocket(ReaderPlusTestSocket *socket,NSError *error){[socket.delegate webSocket:socket didFailWithError:error];}
static void receiveAudio(ReaderPlusTestSocket *socket,NSData *audio){
 NSData *header=[@"Path:audio\r\n" dataUsingEncoding:NSUTF8StringEncoding];uint8_t length[2]={(uint8_t)(header.length>>8),(uint8_t)header.length};
 NSMutableData *frame=[NSMutableData dataWithBytes:length length:2];[frame appendData:header];[frame appendData:audio];
 [socket.delegate webSocket:socket didReceiveMessageWithData:frame];
}
static void endTurn(ReaderPlusTestSocket *socket){[socket.delegate webSocket:socket didReceiveMessageWithString:@"Path:turn.end\r\n\r\n"];}
static void startConnection(ReaderPlusTestConnection *connection,void(^done)(NSData*,NSError*)){
 [connection synthesize:@"断线重连测试。" voice:@"zh-CN-XiaoxiaoNeural" locale:@"zh-CN" rate:0 completion:done];
}
void ReaderPlusRunConnectionTests(void){
 NSError *reset=[NSError errorWithDomain:NSPOSIXErrorDomain code:ECONNRESET userInfo:@{NSLocalizedDescriptionKey:@"Connection reset by peer"}];
 NSError *wrapped=[NSError errorWithDomain:SRWebSocketErrorDomain code:2145 userInfo:@{NSUnderlyingErrorKey:reset}];
 __block NSUInteger calls=0;__block NSData *result=nil;__block NSError *failure=nil;
 ReaderPlusTestConnection *connection=[ReaderPlusTestConnection new];
 startConnection(connection,^(NSData *audio,NSError *error){calls++;result=audio;failure=error;});
 ReaderPlusTestSocket *old=connection.sockets.lastObject;id<SRWebSocketDelegate> oldDelegate=old.delegate;
 receiveAudio(old,[@"incomplete" dataUsingEncoding:NSUTF8StringEncoding]);failSocket(old,wrapped);
 NSCAssert(calls==0&&old.closed&&!old.delegate,@"A reset closes the failed attempt without reporting a playback error");waitRetry();
 NSCAssert(connection.sockets.count==2,@"Reset retries the same request");
 [oldDelegate webSocket:old didFailWithError:reset];[oldDelegate webSocket:old didReceiveMessageWithString:@"Path:turn.end\r\n\r\n"];
 NSData *complete=[NSMutableData dataWithLength:512];receiveAudio(connection.sockets.lastObject,complete);endTurn(connection.sockets.lastObject);waitRetry();
 NSCAssert(calls==1&&!failure&&[result isEqual:complete]&&connection.sockets.count==2,@"Discard partial audio and late callbacks; complete exactly once with fresh audio");

 connection=[ReaderPlusTestConnection new];calls=0;failure=nil;
 startConnection(connection,^(NSData *audio,NSError *error){calls++;failure=error;NSCAssert(!audio,@"Failed requests cannot yield partial audio");});
 for(NSUInteger attempt=0;attempt<3;attempt++){failSocket(connection.sockets.lastObject,reset);waitRetry();}
 NSCAssert(connection.sockets.count==3&&calls==1&&failure&&[failure.localizedDescription containsString:@"自动重连两次"]&&failure.userInfo[NSUnderlyingErrorKey]==reset,@"Two bounded retries, one actionable error, original diagnostic retained");

 connection=[ReaderPlusTestConnection new];calls=0;startConnection(connection,^(NSData *a,NSError *e){calls++;});
 failSocket(connection.sockets.lastObject,reset);[connection cancel];waitRetry();
 NSCAssert(connection.sockets.count==1&&calls==0,@"Cancel during backoff must not reconnect or call completion");
 startConnection(connection,^(NSData *a,NSError *e){calls++;});waitRetry();
 NSCAssert(connection.sockets.count==2&&calls==0,@"Restart after cancel has no leftover retry");[connection cancel];

 for(NSError *permanent in @[[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorServerCertificateUntrusted userInfo:nil],
  [NSError errorWithDomain:SRWebSocketErrorDomain code:2132 userInfo:@{SRHTTPResponseErrorKey:@403}],
  [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]]){
  connection=[ReaderPlusTestConnection new];calls=0;failure=nil;startConnection(connection,^(NSData *a,NSError *e){calls++;failure=e;});
  failSocket(connection.sockets.lastObject,permanent);waitRetry();NSCAssert(connection.sockets.count==1&&calls==1&&failure==permanent,@"Permanent and cancelled errors must not retry");
 }
 connection=[ReaderPlusTestConnection new];calls=0;startConnection(connection,^(NSData *a,NSError *e){calls++;});
 [(NSTimer*)[connection valueForKey:@"timer"]fire];waitRetry();NSCAssert(connection.sockets.count==2&&calls==0,@"Request timeout can recover with a fresh connection");[connection cancel];
 connection=[ReaderPlusTestConnection new];calls=0;startConnection(connection,^(NSData *a,NSError *e){calls++;});
 ReaderPlusTestSocket *socket=connection.sockets.lastObject;[socket.delegate webSocket:socket didCloseWithCode:1006 reason:nil wasClean:NO];waitRetry();
 NSCAssert(connection.sockets.count==2&&calls==0,@"Premature disconnect retries before a complete turn");[connection cancel];
 connection=[ReaderPlusTestConnection new];calls=0;startConnection(connection,^(NSData *a,NSError *e){calls++;});
 socket=connection.sockets.lastObject;[socket.delegate webSocket:socket didCloseWithCode:1008 reason:@"Policy violation" wasClean:YES];waitRetry();
 NSCAssert(connection.sockets.count==1&&calls==1,@"Policy rejection must remain a permanent failure");
 puts("PASS: reset recovery, partial audio isolation, stale replies, bounded retries, cancellation, timeout and permanent errors");
}
