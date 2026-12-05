FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app
COPY app/requirements-runtime.txt /app/requirements-runtime.txt
RUN pip install --no-cache-dir -r requirements-runtime.txt
COPY app/ /app/
USER 10001:10001
EXPOSE 4178
CMD ["python", "server.py", "--host", "0.0.0.0", "--port", "4178"]
