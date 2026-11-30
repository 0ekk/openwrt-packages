#pragma once
#include <cstddef>
#include <cstdint>
namespace boost {
// CRC-32 (ISO 3309), the STUN FINGERPRINT checksum.
class crc_32_type {
	uint32_t _crc = 0xffffffff;

public:
	void process_bytes(const void *data, size_t size)
	{
		for (auto p = static_cast<const uint8_t *>(data); size--; p++) {
			_crc ^= *p;
			for (int i = 0; i < 8; i++)
				_crc = _crc >> 1 ^ (_crc & 1 ? 0xedb88320 : 0);
		}
	}
	uint32_t checksum() const { return ~_crc; }
};
}
