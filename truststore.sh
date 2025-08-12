#!/usr/bin/env bash

set -e  # 에러 발생 시 즉시 종료하여 중간 생성물로 오염되는 것을 방지

# ===== 사용자 설정 가능한 변수들 =====
CN="kafka.kafka-headless.default.svc"     # (구식) 인증서 CN 값. 요즘 검증은 SAN을 우선하므로 참고용.
KEYSTORE_FILENAME="kafka.keystore.jks"    # 생성할 키스토어 파일명
CA_PASS="capassword"                      # CA 개인키 암호 (임의값 예시)
TRUST_STORE_PASS="truststorepassword"     # truststore(JKS) 암호 (임의값 예시)

VALIDITY_IN_DAYS=3650                     # 인증서 유효기간(일). 10년 예시
DEFAULT_TRUSTSTORE_FILENAME="kafka.truststore.jks"  # truststore 기본 파일명
TRUSTSTORE_WORKING_DIRECTORY="truststore" # truststore 작업 디렉토리
KEYSTORE_WORKING_DIRECTORY="keystore"     # keystore 작업 디렉토리
CA_CERT_FILE="ca-cert"                    # 임시 CA 인증서 파일명 (확장자 없음)
KEYSTORE_SIGN_REQUEST="cert-file"         # CSR 파일명(확장자 없음)
KEYSTORE_SIGN_REQUEST_SRL="ca-cert.srl"   # CA 서명 일련번호 파일(openssl가 관리)
KEYSTORE_SIGNED_CERT="cert-signed"        # 서명된 서버 인증서 파일명(확장자 없음)

# ===== 파일/디렉토리 덮어쓰기 방지용 헬퍼 =====
function file_exists_and_exit() {
  echo "'$1' cannot exist. Move or delete it before"
  echo "re-running this script."
  exit 1
}

# 중요 산출물(또는 작업 디렉토리)이 이미 있으면 중단하여 안전성 확보
#  - KEYSTORE_WORKING_DIRECTORY: keystore 작업 디렉토리
#  - 아래 세 개는 루트 경로 기준 파일명이라, 실제 사용 경로와 다를 수 있음(참고)
for file in "$KEYSTORE_WORKING_DIRECTORY" "$CA_CERT_FILE" "$KEYSTORE_SIGN_REQUEST" "$KEYSTORE_SIGN_REQUEST_SRL" "$KEYSTORE_SIGNED_CERT"
do
  if [ -e "$file" ]; then
    file_exists_and_exit $file
  fi
done

echo "Welcome to the Kafka SSL keystore and truststore generator script."
echo

# truststore(=CA 인증서가 들어있는 신뢰 저장소) 생성 여부 질의
read -p "Do you need to generate a trust store and associated private key? [yn] " generate_trust_store

trust_store_file=""
trust_store_private_key_file=""

if [ "$generate_trust_store" == "y" ]; then
  # truststore 작업 디렉토리가 이미 있으면 안전상 종료
  if [ -e "$TRUSTSTORE_WORKING_DIRECTORY" ]; then
    file_exists_and_exit $TRUSTSTORE_WORKING_DIRECTORY
  fi

  mkdir $TRUSTSTORE_WORKING_DIRECTORY

  # === 사설 CA 키/인증서 생성 ===
  #  - 이 CA로 이후 서버 인증서(CSR)를 서명하여 체인을 구성
  #  - -new -x509 : 자체서명 인증서 생성
  #  - -keyout : CA 개인키 저장 경로
  #  - -out   : CA 인증서 저장 경로
  #  - -days  : 유효기간
  #  - -subj  : DN (예시값), -passout : 개인키 암호
  openssl req -new -x509 \
    -keyout $TRUSTSTORE_WORKING_DIRECTORY/ca-key \
    -out $TRUSTSTORE_WORKING_DIRECTORY/$CA_CERT_FILE \
    -days $VALIDITY_IN_DAYS \
    -subj "/CN=ca/O=pknu/C=KR" \
    -passout pass:"$CA_PASS"

  trust_store_private_key_file="$TRUSTSTORE_WORKING_DIRECTORY/ca-key"

  echo "⛏️ creating truststore file"
  # === truststore(JKS) 생성 및 CA 인증서 import ===
  #  - keytool은 JDK에 포함. JKS 타입 저장소를 만들고 "CARoot" 별칭으로 CA 인증서를 넣음
  #  - Kafka/Java 클라이언트는 여기의 CA를 신뢰하여, 이 CA가 서명한 서버 인증서를 신뢰
  keytool -keystore $TRUSTSTORE_WORKING_DIRECTORY/$DEFAULT_TRUSTSTORE_FILENAME \
    -storetype JKS \
    -alias CARoot -import -file $TRUSTSTORE_WORKING_DIRECTORY/$CA_CERT_FILE \
    -storepass "$TRUST_STORE_PASS"

  trust_store_file="$TRUSTSTORE_WORKING_DIRECTORY/$DEFAULT_TRUSTSTORE_FILENAME"

  # 임시 CA 인증서 파일은 truststore 안으로 들어갔으므로 정리
  rm $TRUSTSTORE_WORKING_DIRECTORY/$CA_CERT_FILE
else
  # === 기존 truststore와 CA 개인키를 재사용하는 경로 ===
  read -e -p "Enter the path of the trust store file: " trust_store_file
  [ -f $trust_store_file ] || { echo "$trust_store_file isn't a file. Exiting."; exit 1; }

  read -e -p "Enter the path of the trust store's private key: " trust_store_private_key_file
  [ -f $trust_store_private_key_file ] || { echo "$trust_store_private_key_file isn't a file. Exiting."; exit 1; }
fi

# 현재 사용할 truststore 파일/CA 개인키 경로 확인 출력
echo "Continuing with:
 - trust store file:        $trust_store_file
 - trust store private key: $trust_store_private_key_file"
