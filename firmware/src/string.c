#include "string.h"

void* memcpy(void* dest, const void* src, size_t n) {
  unsigned char* d = (unsigned char*)dest;
  const unsigned char* s = (const unsigned char*)src;
  for (size_t i = 0; i < n; ++i) d[i] = s[i];
  return dest;
}

void* memset(void* s, int c, size_t n) {
  unsigned char* p = (unsigned char*)s;
  unsigned char v = (unsigned char)c;
  for (size_t i = 0; i < n; ++i) p[i] = v;
  return s;
}

int memcmp(const void* s1, const void* s2, size_t n) {
  const unsigned char* a = (const unsigned char*)s1;
  const unsigned char* b = (const unsigned char*)s2;
  for (size_t i = 0; i < n; ++i) {
    if (a[i] != b[i]) return (int)a[i] - (int)b[i];
  }
  return 0;
}

size_t strlen(const char* s) {
  size_t n = 0;
  while (s[n] != '\0') ++n;
  return n;
}

char* strchr(const char* s, int c) {
  char ch = (char)c;
  for (; *s != '\0'; ++s) {
    if (*s == ch) return (char*)s;
  }
  return (ch == '\0') ? (char*)s : (char*)0;
}

