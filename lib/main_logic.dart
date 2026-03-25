part of 'app.dart';

// 노드 종류 이름(...)
enum NodeType {
  start,
  connect,
  readReg,
  writeReg,
  wait,
  whileLoop,
  end,
  Joint,
  socket,
  socketRead,
  socketServer,
}

class FlowNode {
  //노드 정보
  FlowNode({
    required this.id, // required this.xx 이 생성자를 호출할 때 xx: 값을 꼭 넘겨야 함, 안 넘기면 컴파일 에러
    required this.type,
    required this.pos,
    this.params = const {}, // 생성자에서 params를 안 넘겨주면 기본값으로 빈 맵{} 사용
  }); // const 불변

  final String id; // final - 이 변수는 한 번만 정해서 쓰고, 나중에 못 바꿈, 재할당시 에러 발생
  final NodeType type; // const - 프로그램 시작 전(컴파일 시점) 부터 값이 확정돼 있어야 함.
  Offset pos; // top-left in canvas coords
  Map<String, dynamic> params;
  String? status; // 실행 상태 메시지
  Color? statusColor; // 상태 색상
  // 노드별 카드 크기 (Joint는 상태가 길어 조금 더 크게)
  Size get size {
    switch (type) {
      case NodeType.Joint:
        return const Size(380, 250);
      default:
        return const Size(260, 130);
    }
  }
}

class FlowEdge {
  // 간선(화살표)
  FlowEdge({
    required this.fromId,
    required this.toId,
  }); // required - 필수 값 fromID(시작노드), toID(도착 노드)
  final String fromId; // final 바뀌지 않는 값, 만들어진 간선의 출발/도착지는 중간에 바뀌지 않음
  final String toId;

  @override // override - 부모(기본 Object) 기능을 덮어씀
  bool operator ==(
    Object other,
  ) => // operator - 간선 중복체크 기능 (간선저장목적 자료구조 set에 들어있는 놈들(others)을 검토합니다. )
      other is FlowEdge && other.fromId == fromId && other.toId == toId; // 똑같은 놈 있는지 확인하겠습니다. 똑같은 놈 있으면 True 반환 -> 이러면 간선 매칭 안되야 함.           // is - 타입(자료형, 어떤 타입 클래스) 확인 연산자
  @override // override -
  int get hashCode => Object.hash(fromId, toId); //
}

class MockModbus {
  MockModbus(this.ip, this.port);
  final String ip;
  final int port;
  Socket? _socket;
  int _transactionId = 0;
  final List<int> _buffer = [];

  Future<void> connect() async {
    try {
      _socket = await Socket.connect(
        ip,
        port,
        timeout: const Duration(seconds: 5),
      );
      // 소켓 데이터를 버퍼에 계속 저장
      _socket!.listen((data) {
        _buffer.addAll(data);
      });
    } catch (e) {
      throw Exception('연결 실패: $e');
    }
  }

  void close() {
    _socket?.close();
    _socket = null;
    _buffer.clear();
  }

  // 버퍼에서 응답 읽기
  Future<Uint8List> _readResponse(int expectedLength) async {
    final startTime = DateTime.now();
    while (_buffer.length < expectedLength) {
      await Future.delayed(const Duration(milliseconds: 10));
      if (DateTime.now().difference(startTime).inSeconds > 3) {
        throw Exception('응답 시간 초과');
      }
    }
    final response = Uint8List.fromList(_buffer.sublist(0, expectedLength));
    _buffer.removeRange(0, expectedLength);
    return response;
  }

  // Modbus TCP 프레임 생성
  Uint8List _buildModbusFrame(int functionCode, Uint8List data) {
    _transactionId = (_transactionId + 1) % 65536;
    final frame = BytesBuilder();

    // MBAP Header
    frame.add(_uint16ToBytes(_transactionId)); // Transaction ID
    frame.add([0x00, 0x00]); // Protocol ID (0 = Modbus)
    frame.add(_uint16ToBytes(data.length + 2)); // Length
    frame.addByte(0x01); // Unit ID
    frame.addByte(functionCode); // Function Code
    frame.add(data); // Data

    return frame.toBytes();
  }

  Uint8List _uint16ToBytes(int value) {
    return Uint8List.fromList([
      (value >> 8) & 0xFF, // High byte
      value & 0xFF, // Low byte
    ]);
  }

  int _bytesToUint16(int high, int low) {
    return (high << 8) | low;
  }

  // 0x03 READ_HOLDING_REGISTERS
  Future<List<int>> readHoldingRegisters(int startAddr, int count) async {
    if (_socket == null) throw Exception('연결되지 않음');

    final data = BytesBuilder();
    data.add(_uint16ToBytes(startAddr)); // Starting Address
    data.add(_uint16ToBytes(count)); // Quantity of Registers

    final frame = _buildModbusFrame(0x03, data.toBytes());
    _socket!.add(frame);

    // 최소 응답 헤더 읽기 (MBAP 7바이트 + Function Code 1바이트 + Byte Count 1바이트)
    final header = await _readResponse(9);

    // MBAP Header 검증
    final responseTransId = _bytesToUint16(header[0], header[1]);
    if (responseTransId != _transactionId) {
      throw Exception('Transaction ID 불일치');
    }

    final functionCode = header[7];

    // 에러 체크 (Function Code에 0x80 비트가 설정되어 있으면 에러)
    if (functionCode & 0x80 != 0) {
      final exceptionCode = header[8];
      throw Exception('Modbus 예외: 0x${exceptionCode.toRadixString(16)}');
    }

    if (functionCode != 0x03) {
      throw Exception(
        'Function Code 불일치: 예상 0x03, 실제 0x${functionCode.toRadixString(16)}',
      );
    }

    final byteCount = header[8];

    // 나머지 데이터 읽기
    final dataBytes = await _readResponse(byteCount);

    // 레지스터 값 추출 (각 레지스터는 2바이트)
    final registers = <int>[];
    for (int i = 0; i < byteCount; i += 2) {
      final high = dataBytes[i];
      final low = dataBytes[i + 1];
      registers.add(_bytesToUint16(high, low));
    }

    return registers;
  }

  // 0x06 WRITE_SINGLE_REGISTER
  Future<void> writeSingleRegister(int addr, int value) async {
    if (_socket == null) throw Exception('연결되지 않음');

    final data = BytesBuilder();
    data.add(_uint16ToBytes(addr)); // Register Address
    data.add(_uint16ToBytes(value)); // Register Value

    final frame = _buildModbusFrame(0x06, data.toBytes());
    _socket!.add(frame);

    // 응답 읽기 (MBAP 7바이트 + Function Code 1바이트 + Address 2바이트 + Value 2바이트 = 12바이트)
    final response = await _readResponse(12);

    // MBAP Header 검증
    final responseTransId = _bytesToUint16(response[0], response[1]);
    if (responseTransId != _transactionId) {
      throw Exception('Transaction ID 불일치');
    }

    final functionCode = response[7];

    // 에러 체크
    if (functionCode & 0x80 != 0) {
      final exceptionCode = response[8];
      throw Exception('Modbus 예외: 0x${exceptionCode.toRadixString(16)}');
    }

    if (functionCode != 0x06) {
      throw Exception(
        'Function Code 불일치: 예상 0x06, 실제 0x${functionCode.toRadixString(16)}',
      );
    }

    // 응답에서 주소와 값 추출 (echo back 검증)
    final responseAddr = _bytesToUint16(response[8], response[9]);
    final responseValue = _bytesToUint16(response[10], response[11]);

    // 요청한 값과 응답 값이 일치하는지 확인
    if (responseAddr != addr) {
      throw Exception('주소 불일치: 요청=$addr, 응답=$responseAddr');
    }

    if (responseValue != value) {
      throw Exception('값 불일치: 요청=$value, 응답=$responseValue');
    }
  }
}
