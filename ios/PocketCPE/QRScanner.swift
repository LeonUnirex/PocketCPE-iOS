import SwiftUI
import AVFoundation
struct QRScanner:UIViewControllerRepresentable{
 let onResult:(String)->Void
 func makeUIViewController(context:Context)->ScannerController{ScannerController(onResult:onResult)}
 func updateUIViewController(_ c:ScannerController,context:Context){}
 static func dismantleUIViewController(_ c:ScannerController,coordinator:()){c.stop()}
}
final class ScannerController:UIViewController,AVCaptureMetadataOutputObjectsDelegate{
 let capture=AVCaptureSession();let onResult:(String)->Void;var delivered=false
 init(onResult:@escaping(String)->Void){self.onResult=onResult;super.init(nibName:nil,bundle:nil)}
 required init?(coder:NSCoder){fatalError()}
 override func viewDidLoad(){super.viewDidLoad();view.backgroundColor = .black;AVCaptureDevice.requestAccess(for:.video){[weak self] allowed in DispatchQueue.main.async{guard let self else{return};if allowed{self.setup()}else{self.unavailable("需要相机权限，也可以手动输入配对信息。")}}}}
 func unavailable(_ text:String){let label=UILabel(frame:view.bounds.insetBy(dx:24,dy:24));label.text=text;label.textColor = .white;label.numberOfLines=0;label.textAlignment = .center;view.addSubview(label)}
 func setup(){guard let device=AVCaptureDevice.default(for:.video),let input=try? AVCaptureDeviceInput(device:device),capture.canAddInput(input)else{unavailable("此设备无法使用相机。可手动输入配对信息。");return};capture.addInput(input);let output=AVCaptureMetadataOutput();guard capture.canAddOutput(output)else{return};capture.addOutput(output);output.setMetadataObjectsDelegate(self,queue:.main);output.metadataObjectTypes=[.qr];let preview=AVCaptureVideoPreviewLayer(session:capture);preview.frame=view.bounds;preview.videoGravity = .resizeAspectFill;view.layer.addSublayer(preview);DispatchQueue.global(qos:.userInitiated).async{[capture] in capture.startRunning()}}
 func stop(){DispatchQueue.global().async{[capture] in capture.stopRunning()}}
 func metadataOutput(_ output:AVCaptureMetadataOutput,didOutput objects:[AVMetadataObject],from connection:AVCaptureConnection){guard !delivered,let object=objects.first as? AVMetadataMachineReadableCodeObject,let value=object.stringValue,value.hasPrefix("pocketcpe://pair?")else{return};delivered=true;stop();onResult(value)}
}
