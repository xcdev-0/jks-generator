FULLNAME="my-kafka"        # Helm 릴리스 전체 이름(예: 차트 fullname). 아래 SAN엔 직접 사용하진 않음.
NS="default"               # 네임스페이스. SAN 작성엔 직접 사용하진 않음.
CLUSTER_DOMAIN="cluster.local"  # 클러스터 도메인. SAN 작성엔 직접 사용하진 않음.

# === 1) SAN 목록 파일 생성 ===
# - 현대 TLS 검증은 CN보다 SAN을 우선 사용하므로, 접속에 쓰일 모든 호스트명을 기입
# - 컨트롤러/브로커의 headless 서비스 FQDN(와일드카드 포함)을 넣음
# - 외부에서 IP로 접속한다면 여기 DNS.* 외에 'IP.1 = <공인IP>' 형식도 추가해야 함
cat > openssl-san.cnf <<EOF
[v3_req]
subjectAltName = @alt_names
[alt_names]
DNS.1 = my-kafka.default.svc.cluster.local
DNS.2 = my-kafka.default.svc
DNS.3 = *.my-kafka-controller-headless.default.svc.cluster.local
DNS.4 = *.my-kafka-controller-headless.default.svc
DNS.5 = *.my-kafka-broker-headless.default.svc.cluster.local
DNS.6 = *.my-kafka-broker-headless.default.svc
EOF

# === 2) 기본 변수 설정 ===
CN="kafka.kafka-headless.default.svc"     # keytool -genkey 시 dname에 들어갈 CN(참고용). 실제 검증은 SAN 기준.
KEYSTORE_FILENAME="kafka.keystore.jks"    # 최종 생성할 keystore 파일명
CA_PASS="capassword"                      # CA 개인키 암호(기존 truststore의 ca-key 암호와 일치해야 함)
KEY_STORE_PASS="keystorepassword"         # keystore 비밀번호 (storepass/keypass 모두 동일 사용)
TRUST_STORE_PASS="truststorepassword"     # truststore(JKS) 비밀번호

VALIDITY_IN_DAYS=3650                     # 인증서 유효기간(일). 10년 예시
DEFAULT_TRUSTSTORE_FILENAME="kafka.truststore.jks" # (정보성) truststore 기본 파일명
TRUSTSTORE_WORKING_DIRECTORY="truststore" # truststore 작업 디렉토리
KEYSTORE_WORKING_DIRECTORY="keystore"     # keystore 작업 디렉토리
CA_CERT_FILE="ca-cert"                    # 임시로 내보낼 CA 인증서 파일명(확장자 없음)
KEYSTORE_SIGN_REQUEST="cert-file"         # CSR 파일명(확장자 없음)
KEYSTORE_SIGN_REQUEST_SRL="ca-cert.srl"   # openssl -CAcreateserial이 만드는 일련번호 파일명
KEYSTORE_SIGNED_CERT="cert-signed"        # CA로 서명된 서버 인증서 파일명(확장자 없음)

# === 3) 기존 truststore/CA 키 사용 경로 ===
# - 이미 만들어 둔 truststore(.jks)와 CA 개인키(PEM)가 있다고 가정
trust_store_private_key_file="truststore/ca-key"           # CA 개인키 경로(절대 외부 유출 금지)
trust_store_file="truststore/kafka.truststore.jks"         # truststore(JKS) 경로(여기에 CA 인증서가 들어있어야 함)

# keystore 작업 디렉토리 준비
mkdir -p "$KEYSTORE_WORKING_DIRECTORY"

# ===============================
# Generate the keystore and self-signed cert
# ===============================

# === 4) keystore + 자체서명(임시) 키/인증서 생성 ===
# - keytool -genkey로 생성된 self-signed cert는 '임시' 용도
# - 다음 단계에서 CSR 생성 후 '사설 CA'로 다시 서명하여 최종 서버 인증서를 덮어씌움
echo "🪸 keystore jks file"
keytool -keystore $KEYSTORE_WORKING_DIRECTORY/$KEYSTORE_FILENAME \
  -storetype JKS \
  -alias localhost \                     # keystore 안에서 키쌍을 식별하는 '별칭'. 이후 단계에서도 동일 별칭 사용해야 함
  -validity $VALIDITY_IN_DAYS \
  -keyalg RSA \
  -genkey \
  -dname "CN=${CN}, OU=Dev, O=pknu, L=Busan, ST=Busan, C=KR" \  # DN 정보. CN은 관례상 넣지만 SAN이 실제 검증 기준.
  -storepass "$KEY_STORE_PASS" \
  -keypass "$KEY_STORE_PASS"

# === 5) truststore에서 CA 인증서를 추출(PEM) ===
# - CSR 서명을 위해 openssl에 전달할 CA cert가 필요
echo "🍀 exporting ca cert from trust store (to sign csr)"
keytool -keystore $trust_store_file -export -alias CARoot -rfc -file $CA_CERT_FILE \
  -storetype JKS \
  -storepass "$TRUST_STORE_PASS"

# === 6) keystore 안의 키쌍(별칭: localhost)로 CSR 생성 ===
echo "🪸 generating csr"
keytool -keystore $KEYSTORE_WORKING_DIRECTORY/$KEYSTORE_FILENAME -alias localhost \
  -storetype JKS \
  -certreq -file $KEYSTORE_SIGN_REQUEST \
  -storepass "$KEY_STORE_PASS" \
  -keypass "$KEY_STORE_PASS"

# === 7) 사설 CA로 CSR 서명 → 서버 인증서 발급 ===
# - openssl x509 -req 로 CSR에 서명
# - -extfile/-extensions 를 사용해 SAN(위에서 만든 openssl-san.cnf의 v3_req)을 실제 인증서에 포함
echo "🪸 generating crt using ca'cert"
echo "(Sign the CSR with the CA private key)"
openssl x509 -req \
  -in "$KEYSTORE_SIGN_REQUEST" \
  -CA "$CA_CERT_FILE" -CAkey "$trust_store_private_key_file" \
  -out "$KEYSTORE_SIGNED_CERT" \
  -days "$VALIDITY_IN_DAYS" -CAcreateserial \    # ca-cert.srl 파일 생성/갱신
  -extfile openssl-san.cnf -extensions v3_req \  # SAN 적용 핵심
  -passin pass:"$CA_PASS"                        # CA 개인키 암호

# === 8) keystore에 CA 루트 인증서도 넣기(체인 완성용) ===
# - 브라우저/클라이언트가 풀 체인을 제공받을 수 있도록, keystore에 CARoot도 import
echo "🪼 import ca cert into keystore"
keytool -keystore $KEYSTORE_WORKING_DIRECTORY/$KEYSTORE_FILENAME -alias CARoot \
  -storetype JKS \
  -import -file $CA_CERT_FILE \
  -storepass "$KEY_STORE_PASS" \
  -noprompt

# 임시 CA cert 파일 정리(이미 keystore와 truststore에 각각 들어가 있으므로 삭제)
rm $CA_CERT_FILE

# === 9) 서명된 서버 인증서를 keystore에 import(최종) ===
# - 같은 별칭(localhost)에 기존 self-signed를 덮어씌우는 동작
echo "🪼 Import the signed cert into keystore"
keytool -keystore $KEYSTORE_WORKING_DIRECTORY/$KEYSTORE_FILENAME -alias localhost \
  -storetype JKS \
  -import -file $KEYSTORE_SIGNED_CERT \
  -storepass "$KEY_STORE_PASS" \
  -noprompt

# === 10) 중간 산출물 정리 여부 확인 ===
# - CSR, 서명된 인증서(파일), 일련번호 파일 등을 삭제해 깔끔하게 마무리
read -p "Delete intermediate files? [yn] " delete_intermediate_files
if [ "$delete_intermediate_files" == "y" ]; then
  rm $KEYSTORE_SIGN_REQUEST_SRL   # openssl -CAcreateserial이 만든 시리얼 파일(예: ca-cert.srl)
  rm $KEYSTORE_SIGN_REQUEST       # CSR 파일
  rm $KEYSTORE_SIGNED_CERT        # 서명된 서버 인증서(파일). keystore에 이미 import됨
fi
