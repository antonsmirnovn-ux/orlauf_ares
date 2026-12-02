import Combine
import CoreBluetooth
import Foundation

@MainActor
final class AresBluetooth: NSObject, ObservableObject {
    @Published private(set) var ready = false
    @Published private(set) var connecting = false
    @Published private(set) var level: Int?
    @Published private(set) var status = "Тренажёр не подключён"

    private let fitnessMachine = CBUUID(string: "1826")
    private let controlPointID = CBUUID(string: "2AD9")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var controlPoint: CBCharacteristic?
    private var scanTimeout: Task<Void, Never>?
    private var commandTimeout: Task<Void, Never>?
    private var expectedResponse: UInt8?
    private var pendingLevel: Int?
    private var desiredLevel: Int?
    private var waitingForBluetooth = false

    func connect() {
        guard !ready, !connecting, peripheral == nil else { return }
        connecting = true
        status = "Подготовка Bluetooth…"
        if let central {
            beginScan(central)
        } else {
            waitingForBluetooth = true
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func setLevel(_ newLevel: Int) {
        guard ready, (1...32).contains(newLevel) else { return }
        desiredLevel = newLevel
        sendDesiredLevel()
    }

    private func beginScan(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            finish(status: "Включи Bluetooth и разреши доступ приложению")
            return
        }
        status = "Ищем Orlauf Ares…"
        central.scanForPeripherals(withServices: [fitnessMachine])
        scanTimeout?.cancel()
        scanTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.finish(status: "Прокрути педали и подключись снова")
        }
    }

    private func finish(status message: String) {
        scanTimeout?.cancel()
        commandTimeout?.cancel()
        central?.stopScan()
        if let peripheral, peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        controlPoint = nil
        expectedResponse = nil
        pendingLevel = nil
        desiredLevel = nil
        waitingForBluetooth = false
        level = nil
        ready = false
        connecting = false
        status = message
    }

    private func sendDesiredLevel() {
        guard let desiredLevel, desiredLevel != level, expectedResponse == nil else { return }
        let scaled = UInt16(desiredLevel * 10)
        pendingLevel = desiredLevel
        send([0x04, UInt8(truncatingIfNeeded: scaled), UInt8(scaled >> 8)])
    }

    private func send(_ bytes: [UInt8]) {
        guard let peripheral, let controlPoint, let opcode = bytes.first else { return }
        expectedResponse = opcode
        commandTimeout?.cancel()
        commandTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.finish(status: "Ares не ответил. Подключись снова")
        }
        peripheral.writeValue(Data(bytes), for: controlPoint, type: .withResponse)
    }
}

// Core Bluetooth calls these delegates on the main queue selected above.
extension AresBluetooth: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if waitingForBluetooth, central.state != .unknown, central.state != .resetting {
            waitingForBluetooth = false
            beginScan(central)
        } else if central.state != .poweredOn, !waitingForBluetooth {
            finish(status: "Bluetooth недоступен")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let names = [advertisedName, peripheral.name].compactMap { $0 }
        guard connecting, self.peripheral == nil,
              names.contains(where: {
                  let name = $0.lowercased().filter { $0.isLetter || $0.isNumber }
                  return name.hasPrefix("orlauf") && name.contains("ares")
              }) else { return }
        self.peripheral = peripheral
        central.stopScan()
        status = "Подключаем Ares…"
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        peripheral.delegate = self
        peripheral.discoverServices([fitnessMachine])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        finish(status: "Не удалось подключиться к Ares")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral === peripheral else { return }
        finish(status: "Связь с Ares потеряна")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == fitnessMachine }) else {
            finish(status: "Сервис тренажёра недоступен")
            return
        }
        peripheral.discoverCharacteristics([controlPointID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil,
              let point = service.characteristics?.first(where: { $0.uuid == controlPointID }),
              point.properties.contains([.write, .indicate]) else {
            finish(status: "Управление нагрузкой недоступно")
            return
        }
        controlPoint = point
        peripheral.setNotifyValue(true, for: point)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic.uuid == controlPointID else { return }
        guard error == nil, characteristic.isNotifying else {
            finish(status: "Не удалось включить ответы Ares")
            return
        }
        send([0x00])
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic.uuid == controlPointID, error != nil else { return }
        finish(status: "Ares не получил команду")
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic.uuid == controlPointID else { return }
        guard error == nil else {
            finish(status: "Не удалось прочитать ответ Ares")
            return
        }
        guard let data = characteristic.value, let opcode = expectedResponse else { return }
        let bytes = Array(data)
        guard bytes.count >= 3, bytes[0] == 0x80, bytes[1] == opcode else { return }
        commandTimeout?.cancel()
        expectedResponse = nil
        guard bytes[2] == 0x01 else {
            finish(status: opcode == 0 ? "Ares не разрешил управление" : "Ares отклонил изменение нагрузки")
            return
        }
        if opcode == 0x00 {
            scanTimeout?.cancel()
            status = "Ares подключён"
            connecting = false
            ready = true
        } else {
            level = pendingLevel
            pendingLevel = nil
            sendDesiredLevel()
        }
    }
}
